// `ConnectorClient` against a fake service, as connector-ts's connector-client.test.ts. The fake
// refuses what today's service refuses (a draft with `aliases`: 501 `not_in_this_version`), takes a
// draft on the slot's version that adds tables and fields (`draft_outdated` on another version),
// refuses `labels` as an unknown key when `refuseLabels` says so, lists tables with `kind` `base`
// and their source key, replays a write
// sent again under its key (and refuses other content under it as `invalid_argument` /
// `idempotency_key_reuse`). Writes by source key end as the real service's would for a row nobody
// else touched (created the first time, unchanged when the same, updated when not), or as `byKey`
// says for a key; a revoke by source key takes away the row its key found, and counts it in
// `external_key_summary.revoked`. `changes` rewrites its answers on a path, as a later service would
// give them.

import 'dart:convert';

import 'package:saveslot_connector/saveslot_connector.dart';
import 'package:test/test.dart';

import 'fake.dart';

const manifest = ConnectorManifest(
  id: 'com.example.mail',
  name: 'Mail',
  description: 'Messages from a mailbox.',
  logo: 'https://example.com/mail.png',
  version: '1.2.0',
  publisher: 'Example',
  platforms: [ConnectorPlatform.cloud],
);

const messages = TableDefinition(
  name: 'messages',
  description: 'One message received',
  time: TableTime.event('received_at'),
  fields: [
    FieldDefinition('message_id', FieldType.text, 'The Message-ID', required: true),
    FieldDefinition('received_at', FieldType.zonedDatetime, 'When received', required: true),
    FieldDefinition('subject', FieldType.text, 'The subject'),
  ],
);

const notes = TableDefinition(
  name: 'notes',
  description: 'A note about the mailbox',
  time: TableTime.none,
  fields: [FieldDefinition('text', FieldType.text, 'The note')],
);

class MailProvider implements ConnectorProvider {
  final List<TableDefinition> tables;

  MailProvider([this.tables = const [messages, notes]]);

  @override
  SchemaBuilder defineSchema(SchemaBuilder schema) {
    schema.addSlot('mail', 'Asia/Shanghai');
    tables.forEach(schema.addTable);
    return schema;
  }
}

class SchemaOf implements ConnectorProvider {
  final SchemaBuilder Function(SchemaBuilder) define;

  SchemaOf(this.define);

  @override
  SchemaBuilder defineSchema(SchemaBuilder schema) => define(schema);
}

class MailMessage extends SlotRecord {
  final String id;
  final String subject;

  const MailMessage(this.id, this.subject);

  @override
  String table() => 'messages';

  @override
  Map<String, Object?> fields() => {
    'message_id': id,
    'received_at': '2026-11-18T09:00:00+08:00[Asia/Shanghai]',
    'subject': subject,
  };
}

class Note extends SlotRecord {
  final Map<String, Object?> _fields;

  Note(String text, [Map<String, Object?> extra = const {}]) : _fields = {'text': text, ...extra};

  @override
  String table() => 'notes';

  @override
  Map<String, Object?> fields() => _fields;
}

class Lap extends SlotRecord {
  @override
  String table() => 'laps';

  @override
  Map<String, Object?> fields() => {};
}

/// Rides from an app: a timeless table keyed by (origin, ride_id), or by [key].
TableDefinition ridesTable([List<String>? key = const ['origin', 'ride_id']]) => TableDefinition(
  name: 'rides',
  description: 'One ride taken',
  time: TableTime.none,
  fields: const [
    FieldDefinition('origin', FieldType.text, 'The app', required: true),
    FieldDefinition('ride_id', FieldType.text, "The ride's ID there", required: true),
    FieldDefinition('fare', FieldType.integer, 'What it cost'),
  ],
  externalKey: key,
);

final rides = ridesTable();

class Ride extends SlotRecord {
  final Map<String, Object?> _fields;

  Ride(String id, int fare, [Map<String, Object?> extra = const {}])
    : _fields = {'origin': 'app', 'ride_id': id, 'fare': fare, ...extra};

  @override
  String table() => 'rides';

  @override
  Map<String, Object?> fields() => _fields;
}

/// A record of [table] with exactly [fields].
class RecordOf extends SlotRecord {
  final String _table;
  final Map<String, Object?> _fields;

  RecordOf(this._table, this._fields);

  @override
  String table() => _table;

  @override
  Map<String, Object?> fields() => _fields;
}

/// The slot `mail` with rides keyed by (origin, ride_id), or by [key], and notes.
SlotState ridesState([List<String> key = const ['origin', 'ride_id']]) => (
  2,
  [
    ('rides', ['origin', 'ride_id', 'fare'], key),
    ('notes', ['text'], null),
  ],
);

/// A table: its name, its fields and its source key (null for none).
typedef FakeTable = (String, List<String>, List<String>?);
typedef SlotState = (int, List<FakeTable>);

SlotState mailState() => (
  3,
  [
    ('messages', ['message_id', 'received_at', 'subject'], null),
    ('notes', ['text'], null),
  ],
);

/// A service holding at most the slot `mail`, as `state` says; a draft can only create it.
class FakeService {
  SlotState? slot;
  final String draftOutcome;
  final List<int> statuses;
  final keys = <String, (String, Map<String, Object?>)>{};
  final seen = <Seen>[];

  /// How a write by this source key (its `external_key`, as JSON) ends, other than by comparison.
  final Map<String, String> byKey;

  /// Answers to a path as a later service gives them.
  final Map<String, Map<String, Object?> Function(Map<String, Object?>)> changes;

  /// Per table and source key (as JSON): the `set` last delivered, as JSON.
  final delivered = <String, String>{};

  /// How a draft on the slot's version ends.
  final String growOutcome;

  /// Before the first draft on the slot's version: another installation adds the same first, so
  /// that draft is outdated.
  bool raced;

  /// Refuses a draft with `labels` as the service itself does: a key it does not know.
  final bool refuseLabels;

  /// A field value the fake refuses as `validation_failed`, naming the op that has it.
  final Object? invalid;

  /// A revoke refused as `malformed`, naming the op at this index of its write.
  final int? refuseRevokeOp;

  FakeService(
    this.slot, {
    this.draftOutcome = 'applied',
    List<int> statuses = const [],
    this.byKey = const {},
    this.changes = const {},
    this.growOutcome = 'applied',
    this.raced = false,
    this.refuseLabels = false,
    this.invalid,
    this.refuseRevokeOp,
  }) : statuses = [...statuses];

  late final http = fakeHttp(seen, answer);

  Answer answer(Seen req) {
    final reply = route(req);
    final change = changes[req.path.split('?').first];
    if (change == null || reply is! Reply || reply.status != 200) return reply;
    return Reply(
      reply.status,
      jsonEncode(change(jsonDecode(reply.body) as Map<String, Object?>)),
      reply.headers,
    );
  }

  List<Seen> posts() => seen.where((s) => s.method == 'POST').toList();

  Reply json(int status, Object body) => Reply(status, jsonEncode(body));

  Reply later(String param) => json(501, {
    'error': {'code': 'not_in_this_version', 'param': param, 'message': param},
  });

  Answer route(Seen req) {
    if (statuses.isNotEmpty) {
      final status = statuses.removeAt(0);
      if (status != 200) {
        return json(status, {
          'error': {'code': 'unauthenticated', 'message': 'not valid'},
        });
      }
    }
    final uri = Uri.parse('https://x${req.path}');
    final current = slot;
    if (uri.path == '/v1/slots/mail') {
      if (current == null) {
        return json(404, {
          'error': {'code': 'not_found'},
        });
      }
      return json(200, {
        'level': 'list',
        'total': 1,
        'slots': [
          {
            'slot': 'mail',
            'slot_id': 'sl_mail',
            'sv': current.$1,
            'timezone': 'Asia/Shanghai',
            'tables': [
              for (final t in current.$2) {'table': t.$1, 'kind': 'base', 'description': ''},
            ],
          },
        ],
      });
    }
    if (uri.path == '/v1/slots/mail/tables' && current != null) {
      final names = uri.queryParameters['tables']!.split(',');
      final tables = [for (final n in names) current.$2.where((t) => t.$1 == n).firstOrNull];
      if (tables.contains(null)) {
        return json(404, {
          'error': {'code': 'unknown_table'},
        });
      }
      return json(200, {
        'level': 'table',
        'tables': [
          for (final t in tables.nonNulls)
            {
              'table': t.$1,
              'slot': 'mail',
              'sv': current.$1,
              'timezone': 'Asia/Shanghai',
              'kind': 'base',
              'description': '',
              'fields': [
                for (final f in t.$2) {'name': f, 'type': 'text', 'description': f},
              ],
              if (t.$3 != null) 'external_key': t.$3,
            },
        ],
      });
    }
    if (uri.path == '/v1/slots/mail/schema' && current != null) {
      return json(200, {
        'level': 'schema',
        'slot': 'mail',
        'sv': current.$1,
        'document': {
          'slot': 'mail',
          'base_version': current.$1,
          'timezone': 'Asia/Shanghai',
          'tables': [
            for (final t in current.$2)
              {
                'name': t.$1,
                'id': 't_${t.$1}',
                'kind': 'base',
                'fields': [
                  for (final f in t.$2) {'name': f, 'id': 'f_$f', 'type': 'text'},
                ],
                if (t.$3 != null) 'external_key': t.$3,
              },
          ],
        },
      });
    }
    if (uri.path == '/v1/drafts' && refuseLabels) {
      final document = (req.body! as Map<String, Object?>)['document']! as Map<String, Object?>;
      for (final (i, t) in (document['tables']! as List<Object?>).indexed) {
        if ((t! as Map<String, Object?>).containsKey('labels')) {
          return json(400, {
            'error': {
              'code': 'invalid_argument',
              'reason': 'malformed',
              'param': 'tables/$i/labels',
              'message': 'unknown key',
            },
          });
        }
      }
    }
    if (uri.path == '/v1/drafts' &&
        ((req.body! as Map<String, Object?>)['document']!
                as Map<String, Object?>)['base_version'] !=
            null) {
      final document = (req.body! as Map<String, Object?>)['document']! as Map<String, Object?>;
      if (current == null) {
        return json(404, {
          'error': {'code': 'not_found', 'message': 'no slot'},
        });
      }
      SlotState grow(SlotState state) {
        final tables = [
          for (final t in state.$2) (t.$1, [...t.$2], t.$3),
        ];
        for (final t in (document['tables']! as List<Object?>).cast<Map<String, Object?>>()) {
          final fields = [
            for (final f in t['fields']! as List<Object?>)
              (f! as Map<String, Object?>)['name']! as String,
          ];
          final at = tables.indexWhere((x) => x.$1 == t['name']);
          if (at < 0) {
            tables.add((
              t['name']! as String,
              fields,
              (t['external_key'] as List<Object?>?)?.cast<String>(),
            ));
          } else {
            tables[at] = (tables[at].$1, fields, tables[at].$3);
          }
        }
        return (state.$1 + 1, tables);
      }

      var now = current;
      if (raced) {
        raced = false;
        slot = now = grow(now);
      }
      if (document['base_version'] != now.$1) {
        return json(409, {
          'error': {
            'code': 'draft_outdated',
            'reason': 'base_version',
            'current_sv': now.$1,
            'message': 'outdated',
          },
        });
      }
      final target = now.$1 + 1;
      if (growOutcome == 'applied') slot = grow(now);
      return json(200, {
        'draft': 'dr_2',
        'slot': 'mail',
        'slot_id': 'sl_mail',
        'target_sv': target,
        'outcome': growOutcome,
        if (growOutcome == 'applied') 'sv': target,
      });
    }
    if (uri.path == '/v1/drafts') {
      final document = (req.body! as Map<String, Object?>)['document']! as Map<String, Object?>;
      final listed = (document['tables']! as List<Object?>).cast<Map<String, Object?>>();
      for (final (i, t) in listed.indexed) {
        if (t.containsKey('aliases')) return later('tables/$i/aliases');
      }
      if (draftOutcome == 'applied') {
        slot = (
          1,
          [
            for (final t in listed)
              (
                t['name']! as String,
                [
                  for (final f in (t['fields']! as List<Object?>))
                    (f! as Map<String, Object?>)['name']! as String,
                ],
                (t['external_key'] as List<Object?>?)?.cast<String>(),
              ),
          ],
        );
      }
      return json(200, {
        'draft': 'dr_1',
        'slot': 'mail',
        'slot_id': 'sl_mail',
        'target_sv': 1,
        'outcome': draftOutcome,
        if (draftOutcome == 'applied') 'sv': 1,
      });
    }
    if (uri.path == '/v1/writes') {
      final key = req.headers['idempotency-key'] ?? '';
      final done = keys[key];
      if (done != null && done.$1 != req.raw) {
        return json(400, {
          'error': {
            'code': 'invalid_argument',
            'reason': 'idempotency_key_reuse',
            'message': 'the idempotency key was used with another request',
          },
        });
      }
      if (done != null) return json(200, {...done.$2, 'replayed': true});
      final sent = [
        for (final op in (req.body! as Map<String, Object?>)['ops']! as List<Object?>)
          op! as Map<String, Object?>,
      ];
      final refused = refuseRevokeOp;
      if (refused != null && refused < sent.length && sent[refused]['intent'] == 'revoke') {
        return json(400, {
          'error': {
            'code': 'invalid_argument',
            'reason': 'malformed',
            'param': 'ops/$refused/external_key',
            'message': 'malformed',
          },
        });
      }
      for (final (i, op) in sent.indexed) {
        final set = op['set'];
        if (invalid == null || set is! Map<String, Object?>) continue;
        final field = set.entries.where((e) => e.value == invalid).firstOrNull?.key;
        if (field == null) continue;
        return json(422, {
          'error': {
            'code': 'validation_failed',
            'message': 'a value is not valid',
            'details': [
              {'op': i, 'table': op['table'], 'field': field, 'code': 'type_mismatch'},
            ],
          },
        });
      }
      final keyed = [
        for (final op in (req.body! as Map<String, Object?>)['ops']! as List<Object?>)
          if ((op! as Map<String, Object?>).containsKey('external_key')) op as Map<String, Object?>,
      ];
      final summary = {'created': 0, 'updated': 0, 'unchanged': 0, 'pending': 0, 'skipped': 0};
      if (keyed.any((op) => op['intent'] == 'revoke')) summary['revoked'] = 0;
      final outcomes = [
        for (final op in keyed)
          () {
            final id = jsonEncode(op['external_key']);
            final at = jsonEncode([op['table'], op['external_key']]);
            if (op['intent'] == 'revoke') {
              // A revoke takes away the row its key found; a key with no row is absent.
              if (delivered.remove(at) != null) {
                summary['revoked'] = summary['revoked']! + 1;
                return {'outcome': 'revoked'};
              }
              return {'outcome': 'absent'};
            }
            final set = jsonEncode(op['set']);
            final outcome =
                byKey[id] ??
                (!delivered.containsKey(at)
                    ? 'created'
                    : delivered[at] == set
                    ? 'unchanged'
                    : 'updated');
            if (outcome != 'skipped' && outcome != 'pending') delivered[at] = set;
            summary[outcome] = summary[outcome]! + 1;
            return {'outcome': outcome};
          }(),
      ];
      final receipt = <String, Object?>{
        'status': summary['pending']! > 0 ? 'pending' : 'saved',
        'sv': current?.$1,
        'ops': outcomes,
        'pending': [
          for (var i = 0; i < summary['pending']!; i++) {'item': 'it_$i'},
        ],
        if (keyed.isNotEmpty) 'external_key_summary': summary,
      };
      keys[key] = (req.raw ?? '', receipt);
      return json(200, receipt);
    }
    return json(404, {
      'error': {'code': 'not_found', 'message': 'no such thing'},
    });
  }
}

ConnectorClientBuilder base([FakeService? service, ConnectorProvider? provider]) {
  final b = ConnectorClient.builder()
      .setManifest(manifest)
      .setCredential('sk_conn_fictional')
      .setBaseUrl('https://saveslot.example.com')
      .setProvider(provider ?? MailProvider())
      .setSleep((_) async {});
  if (service != null) b.setHttpClient(service.http);
  return b;
}

Future<SaveslotException?> caught(Object? Function() f) async {
  try {
    final result = f();
    if (result is Future<Object?>) await result;
  } on SaveslotException catch (e) {
    return e;
  }
  return null;
}

void main() {
  setUp(ConnectorClient.reset);

  group('builder', () {
    test('builds and keeps a copy of the manifest', () {
      final sdk = base().build();
      expect(sdk.manifest.id, manifest.id);
      expect(sdk.initialized, isFalse);
      expect(
        () => (sdk.manifest.platforms as List).add(ConnectorPlatform.ios),
        throwsUnsupportedError,
      );
    });

    test('refuses to build without a valid setting, naming it', () async {
      final cases = <(String, ConnectorClientBuilder Function())>[
        ('manifest', () => ConnectorClient.builder().setCredential('c').setBaseUrl('https://x')),
        ('credential', () => base().setCredential('')),
        ('baseUrl', () => base().setBaseUrl('')),
        (
          'provider',
          () => ConnectorClient.builder()
              .setManifest(manifest)
              .setCredential('c')
              .setBaseUrl('https://x'),
        ),
        ('manifest.name', () => base().setManifest(manifest.copyWith(name: ' '))),
        ('manifest.platforms', () => base().setManifest(manifest.copyWith(platforms: []))),
        (
          'manifest.platforms',
          () => base().setManifest(
            manifest.copyWith(platforms: [ConnectorPlatform.ios, ConnectorPlatform.ios]),
          ),
        ),
        (
          'manifest.packages.android',
          () => base().setManifest(
            manifest.copyWith(
              platforms: [ConnectorPlatform.ios, ConnectorPlatform.android],
              packages: {ConnectorPlatform.ios: 'https://apps.apple.com/app/id000'},
            ),
          ),
        ),
        (
          'manifest.packages.flutter',
          () => base().setManifest(
            manifest.copyWith(packages: {ConnectorPlatform.flutter: 'com.example.mail'}),
          ),
        ),
        ('headers.Authorization', () => base().setHeaders({'Authorization': 'Bearer other'})),
        ('headers.idempotency-key', () => base().setHeaders({'idempotency-key': 'k'})),
        ('retries', () => base().setRetries(maxRetries + 1)),
        ('retries', () => base().setRetries(-1)),
        ('timeout', () => base().setTimeout(Duration.zero)),
      ];
      for (final (field, make) in cases) {
        ConnectorClient.reset();
        final error = await caught(() => make().build());
        expect(error?.code, 'invalid_config', reason: field);
        expect(error?.details, {'field': field}, reason: field);
      }
    });

    test('keeps a package address for each mobile platform', () {
      final sdk = base()
          .setManifest(
            manifest.copyWith(
              platforms: [ConnectorPlatform.ios, ConnectorPlatform.android],
              packages: {
                ConnectorPlatform.ios: 'https://apps.apple.com/app/id000',
                ConnectorPlatform.android: 'com.example.mail',
              },
            ),
          )
          .build();
      expect(sdk.manifest.platforms, [ConnectorPlatform.ios, ConnectorPlatform.android]);
      expect(sdk.manifest.packages, {
        ConnectorPlatform.ios: 'https://apps.apple.com/app/id000',
        ConnectorPlatform.android: 'com.example.mail',
      });
    });

    test('has the platforms the service knows, in a fixed order', () {
      expect(ConnectorPlatform.values.map((p) => p.value), [
        'cloud',
        'ios',
        'android',
        'flutter',
        'react_native',
      ]);
    });

    test('builds one instance, reached from anywhere with instance', () async {
      expect((await caught(() => ConnectorClient.instance))?.code, 'not_built');
      final sdk = base().build();
      expect(ConnectorClient.instance, same(sdk));
      expect((await caught(() => base().build()))?.code, 'already_built');
      ConnectorClient.reset();
      expect(base().build(), isNot(same(sdk)));
    });

    test('refuses a credential a token cannot be, without quoting it', () async {
      for (final c in ['slt_secret\nline2', 'slt_secret ', 'slt_秘密']) {
        ConnectorClient.reset();
        final error = await caught(() => base().setCredential(c).build());
        expect(error?.code, 'invalid_config');
        expect(error?.details, {'field': 'credential'});
        expect(error?.message, isNot(contains('secret')));
        expect(error?.cause, isNull);
      }
    });

    test(
      'sends the credential, the SDK and connector in User-Agent (as UTF-8), and the extra headers',
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).setManifest(manifest.copyWith(id: 'com.example.邮件')).setHeaders({
          'X-Trace-Id': 'trace-1',
        }).build();
        await sdk.init();
        final headers = service.seen[0].headers;
        expect(headers['authorization'], 'Bearer sk_conn_fictional');
        expect(
          headers['user-agent'],
          'saveslot-connector-flutter/$sdkVersion (com.example.邮件/1.2.0)',
        );
        expect(headers['x-trace-id'], 'trace-1');
        expect(headers['accept'], 'application/json');
      },
    );
  });

  group('init', () {
    test('creates the slot with every declared table when it does not exist', () async {
      final service = FakeService(null);
      final sdk = base(service).build();
      await sdk.init();
      expect(sdk.initialized, isTrue);
      final drafts = service.posts();
      expect(drafts, hasLength(1));
      final document =
          (drafts[0].body! as Map<String, Object?>)['document']! as Map<String, Object?>;
      expect(document['slot'], 'mail');
      expect(document.containsKey('base_version') && document['base_version'] == null, isTrue);
      expect(document['timezone'], 'Asia/Shanghai');
      expect(
        [
          for (final t in document['tables']! as List<Object?>)
            (t! as Map<String, Object?>)['name'],
        ],
        ['messages', 'notes'],
      );
      expect(drafts[0].headers['x-task-id'], 'com.example.mail');
    });

    test('writes the schema document as connector-ts does', () async {
      final service = FakeService(null);
      await base(service).build().init();
      final document = (service.posts()[0].body! as Map<String, Object?>)['document'];
      expect(
        document,
        jsonDecode('''
          {"slot":"mail","base_version":null,"timezone":"Asia/Shanghai","tables":[
            {"name":"messages","kind":"base","description":"One message received",
             "time":{"type":"event","field":"received_at"},
             "fields":[
               {"name":"message_id","type":"text","description":"The Message-ID","required":true},
               {"name":"received_at","type":"zoned_datetime","description":"When received","required":true},
               {"name":"subject","type":"text","description":"The subject"}]},
            {"name":"notes","kind":"base","description":"A note about the mailbox","time":{"type":"none"},
             "fields":[{"name":"text","type":"text","description":"The note"}]}]}
        '''),
      );
    });

    test(
      "sends each table's and field's labels with the draft, the common fields' included",
      () async {
        final service = FakeService(null);
        final labelled = TableDefinition(
          name: messages.name,
          description: messages.description,
          labels: const {'en': 'Messages', 'zh-CN': '邮件'},
          time: messages.time,
          fields: [...messages.fields, CommonFields.sourceApp],
        );
        await base(
          service,
          SchemaOf((s) => s.addSlot('mail', 'Asia/Shanghai').addTable(labelled)),
        ).build().init();
        final drafts = service.posts();
        expect(drafts, hasLength(1));
        final document =
            (drafts[0].body! as Map<String, Object?>)['document']! as Map<String, Object?>;
        final table = (document['tables']! as List<Object?>)[0]! as Map<String, Object?>;
        expect(table['labels'], {'en': 'Messages', 'zh-CN': '邮件'});
        expect((table['fields']! as List<Object?>).last, {
          'name': 'source_app',
          'type': 'text',
          'description': 'The app that wrote it',
          'labels': {'en': 'App', 'zh-CN': '来源应用', 'zh-TW': '來源應用程式'},
        });
      },
    );

    test(
      'makes the slot without the labels when the service refuses them, as a key it does not know',
      () async {
        final service = FakeService(null, refuseLabels: true);
        final labelled = TableDefinition(
          name: messages.name,
          description: messages.description,
          labels: const {'en': 'Messages', 'zh-CN': '邮件'},
          time: messages.time,
          fields: [...messages.fields, CommonFields.device],
        );
        final sdk = base(
          service,
          SchemaOf((s) => s.addSlot('mail', 'Asia/Shanghai').addTable(labelled)),
        ).build();
        expect(await sdk.init(), const InitResult(pending: null));
        final drafts = service.posts();
        // Refused once for the labels, then made without them.
        expect(drafts, hasLength(2));
        expect(drafts[0].raw, contains('"labels"'));
        expect(drafts[1].raw, isNot(contains('"labels"')));
        expect(drafts[1].raw, contains('"device"'));
        expect(sdk.initialized, isTrue);
      },
    );

    test(
      'creates nothing when the slot has every table, even when init is called at once twice',
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).build();
        await Future.wait([sdk.init(), sdk.init()]);
        await sdk.init();
        expect(service.posts(), isEmpty);
        expect(
          service.seen.where((s) => s.path == '/v1/slots/mail/tables?tables=messages%2Cnotes'),
          hasLength(1),
        );
      },
    );

    test(
      "adds a missing table and missing optional fields in one draft on the slot's version",
      () async {
        final service = FakeService((
          3,
          [
            ('messages', ['message_id', 'received_at'], null),
          ],
        ));
        final sdk = base(service).build();
        expect(await sdk.init(), const InitResult(pending: null));
        expect(sdk.initialized, isTrue);
        final drafts = service.posts();
        expect(drafts, hasLength(1));
        final document = (drafts[0].body! as Map<String, Object?>)['document'];
        // The slot's document as the service gave it, listing only what changes: the table it has
        // with its fields and IDs as they are and the new one after them, and the new table.
        expect(document, {
          'slot': 'mail',
          'base_version': 3,
          'timezone': 'Asia/Shanghai',
          'tables': [
            {
              'name': 'messages',
              'id': 't_messages',
              'kind': 'base',
              'fields': [
                {'name': 'message_id', 'id': 'f_message_id', 'type': 'text'},
                {'name': 'received_at', 'id': 'f_received_at', 'type': 'text'},
                {'name': 'subject', 'type': 'text', 'description': 'The subject'},
              ],
            },
            {
              'name': 'notes',
              'kind': 'base',
              'description': 'A note about the mailbox',
              'time': {'type': 'none'},
              'fields': [
                {'name': 'text', 'type': 'text', 'description': 'The note'},
              ],
            },
          ],
        });
        // Written to at the new version.
        await sdk.write([Note('hello'), const MailMessage('m1', 'Hi')]);
        expect(
          [for (final p in service.posts().skip(1)) (p.body! as Map<String, Object?>)['sv']],
          [4, 4],
        );
      },
    );

    test('reports a missing required field and changes nothing', () async {
      final service = FakeService((
        3,
        [
          ('messages', ['message_id', 'subject'], null),
        ],
      ));
      final sdk = base(service).build();
      final error = await caught(sdk.init);
      expect(error?.code, 'schema_mismatch');
      expect(error?.details, {
        'tables': [
          {
            'table': 'messages',
            'missingFields': ['received_at'],
            'required': true,
          },
        ],
      });
      expect(error?.message, isNot(contains('updateTable')));
      expect(sdk.initialized, isFalse);
      expect(service.posts(), isEmpty);
    });

    test(
      'drafts again on the slot as it is when another draft changed it first, and adds nothing twice',
      () async {
        final service = FakeService((
          3,
          [
            ('messages', ['message_id', 'received_at', 'subject'], null),
          ],
        ), raced: true);
        final sdk = base(service).build();
        expect(await sdk.init(), const InitResult(pending: null));
        // The first draft was outdated; read again, the slot had the table: nothing more sent.
        expect(service.posts(), hasLength(1));
        await sdk.write([Note('hello')]);
        expect((service.posts()[1].body! as Map<String, Object?>)['sv'], 4);
      },
    );

    test('gives up after drafts outdated again and again', () async {
      var n = 0;
      final service = FakeService((
        3,
        [
          ('messages', ['message_id', 'received_at', 'subject'], null),
        ],
      ));
      final outdated = fakeHttp(service.seen, (req) {
        if (req.method == 'POST' && req.path == '/v1/drafts') {
          n++;
          return service.json(409, {
            'error': {'code': 'draft_outdated', 'reason': 'base_version', 'message': 'x'},
          });
        }
        return service.answer(req);
      });
      final sdk = base(null).setHttpClient(outdated).build();
      final error = await caught(sdk.init);
      expect(error?.code, 'draft_outdated');
      expect(error?.status, 409);
      expect(n, 3);
      expect(sdk.initialized, isFalse);
    });

    test(
      'when adding waits for the user: writes the other tables, not those, and does not send it again',
      () async {
        final service = FakeService((
          3,
          [
            ('messages', ['message_id', 'received_at'], null),
            ('notes', ['text'], null),
          ],
        ), growOutcome: 'pending');
        final sdk = base(service).build();
        const waiting = InitResult(
          pending: PendingDraft(draft: 'dr_2', tables: ['messages']),
        );
        expect(await sdk.init(), waiting);
        expect(sdk.initialized, isTrue);
        expect(sdk.pending, waiting.pending);
        final error = await caught(() => sdk.write([const MailMessage('m1', 'Hi')]));
        expect(error?.code, 'schema_pending');
        expect(error?.details, {'draft': 'dr_2', 'table': 'messages'});
        await sdk.write([Note('hello')]);
        // Asked again: still waiting, and the draft is not sent again (it would replace the one
        // the user is asked about).
        expect(await sdk.init(), waiting);
        expect(service.posts().where((p) => p.path == '/v1/drafts'), hasLength(1));
        // The user confirmed it.
        service.slot = (
          4,
          [
            ('messages', ['message_id', 'received_at', 'subject'], null),
            ('notes', ['text'], null),
          ],
        );
        expect(await sdk.init(), const InitResult(pending: null));
        expect(sdk.pending, isNull);
        await sdk.write([const MailMessage('m1', 'Hi')]);
      },
    );

    test("stops when creating waits for the user's confirmation", () async {
      final sdk = base(FakeService(null, draftOutcome: 'pending')).build();
      final error = await caught(sdk.init);
      expect(error?.code, 'schema_pending');
      expect(error?.details, {'draft': 'dr_1'});
      expect(sdk.initialized, isFalse);
    });

    test('stays uninitialized when the credential is refused, and can try again', () async {
      final sdk = base(FakeService(mailState(), statuses: [401])).build();
      final error = await caught(sdk.init);
      expect(error?.code, 'unauthenticated');
      expect(error?.status, 401);
      expect(sdk.initialized, isFalse);
      await sdk.init();
      expect(sdk.initialized, isTrue);
    });

    test('refuses an unusable schema, sending no draft', () async {
      final cases = <SchemaBuilder Function(SchemaBuilder)>[
        (s) => s.addTable(messages),
        (s) => s.addSlot('mail', 'UTC'),
        (s) => s.addSlot('mail', 'UTC').addSlot('other', 'UTC'),
        (s) => s.addSlot('mail', 'UTC').addTable(messages).addTable(messages.renamed('Messages')),
        // A label under something that is not a language tag.
        (s) => s
            .addSlot('mail', 'UTC')
            .addTable(
              TableDefinition(
                name: messages.name,
                description: messages.description,
                labels: const {'en US': 'Messages'},
                time: messages.time,
                fields: messages.fields,
              ),
            ),
        // An empty label of a field.
        (s) => s
            .addSlot('mail', 'UTC')
            .addTable(
              TableDefinition(
                name: messages.name,
                description: messages.description,
                time: messages.time,
                fields: [
                  CommonFields.device.copyWith(labels: {'en': ' '}),
                ],
              ),
            ),
      ];
      for (final define in cases) {
        ConnectorClient.reset();
        final service = FakeService(null);
        expect(
          (await caught(() => base(service, SchemaOf(define)).build().init()))?.code,
          'invalid_schema',
        );
        expect(service.posts(), isEmpty);
      }
    });
  });

  group('write', () {
    test('refuses before init', () async {
      final sdk = base(FakeService(mailState())).build();
      expect((await caught(() => sdk.write([Note('hi')])))?.code, 'not_initialized');
    });

    test(
      "writes records by table, as inserts, with the slot's version and the manifest id as task",
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).build();
        await sdk.init();
        final result = await sdk.write([
          const MailMessage('m1', 'Hello'),
          Note('checked'),
          const MailMessage('m1', 'Hello again'),
        ]);
        final [messagesPost, notesPost] = service.posts();
        expect(messagesPost.body, {
          'sv': 3,
          'ops': [
            for (final subject in ['Hello', 'Hello again'])
              {
                'intent': 'insert',
                'table': 'mail.messages',
                'set': {
                  'message_id': 'm1',
                  'received_at': '2026-11-18T09:00:00+08:00[Asia/Shanghai]',
                  'subject': subject,
                },
              },
          ],
        });
        expect(notesPost.body, {
          'sv': 3,
          'ops': [
            {
              'intent': 'insert',
              'table': 'mail.notes',
              'set': {'text': 'checked'},
            },
          ],
        });
        expect(messagesPost.headers['x-task-id'], 'com.example.mail');
        expect(result, const WriteResult(records: 3, created: 3, replayed: 0, pending: 0));
      },
    );

    test('splits large writes, each under its own key derived from the given one', () async {
      final service = FakeService(mailState());
      final sdk = base(service).build();
      await sdk.init();
      await sdk.write([for (var i = 0; i < 250; i++) Note('note $i')], key: 'sync-7', task: '整理账单');
      expect(service.posts().map((p) => p.headers['idempotency-key']), [
        'sync-7.notes.0',
        'sync-7.notes.1',
        'sync-7.notes.2',
      ]);
      expect(
        service.posts().map(
          (p) => ((p.body! as Map<String, Object?>)['ops']! as List<Object?>).length,
        ),
        [100, 100, 50],
      );
      expect(service.posts()[0].headers['x-task-id'], '整理账单');
    });

    test('counts a write sent again under the same key as replayed, not created', () async {
      final sdk = base(FakeService(mailState())).build();
      await sdk.init();
      final records = [for (var i = 0; i < 150; i++) Note('note $i')];
      expect(
        await sdk.write(records, key: 'k'),
        const WriteResult(records: 150, created: 150, replayed: 0, pending: 0),
      );
      expect(
        await sdk.write(records, key: 'k'),
        const WriteResult(records: 150, created: 0, replayed: 150, pending: 0),
      );
    });

    test(
      'refuses a table not declared, a bad task, and a key too long for a later part, sending nothing',
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).build();
        await sdk.init();
        expect((await caught(() => sdk.write([Lap()])))?.code, 'unknown_table');
        expect(
          (await caught(() => sdk.write([Note('x')], task: ' padded ')))?.code,
          'invalid_argument',
        );
        // `<key>.notes.0` is 256 characters, `<key>.notes.10` is 257.
        final many = [for (var i = 0; i < 1100; i++) Note('note $i')];
        expect((await caught(() => sdk.write(many, key: 'k' * 248)))?.code, 'invalid_argument');
        expect(service.posts(), isEmpty);
      },
    );

    test('refuses a record JSON cannot carry before sending anything, naming it', () async {
      final service = FakeService(mailState());
      final sdk = base(service).build();
      await sdk.init();
      final cycle = <String, Object?>{};
      cycle['self'] = cycle;
      for (final bad in <Map<String, Object?>>[
        {'count': BigInt.from(10)},
        {'cycle': cycle},
        {'when': DateTime(2026)},
      ]) {
        final error = await caught(() => sdk.write([Note('fine'), Note('bad', bad)], key: 'k'));
        expect(error?.code, 'invalid_argument');
        expect(error?.status, isNull);
        expect(error?.details, {'table': 'notes', 'record': 1});
      }
      expect(service.posts(), isEmpty);
    });

    test('refuses a record holding NaN or an infinity before sending anything, naming it', () async {
      final service = FakeService(mailState());
      final sdk = base(service).build();
      await sdk.init();
      for (final value in [double.nan, double.infinity, double.negativeInfinity]) {
        for (final bad in <Map<String, Object?>>[
          {'n': value},
          {
            'l': [1, value],
          },
          {
            'm': {'value': value},
          },
        ]) {
          final error = await caught(() => sdk.write([Note('fine'), Note('bad', bad)], key: 'k'));
          expect(error?.code, 'invalid_argument');
          expect(error?.status, isNull);
          expect(error?.details, {'table': 'notes', 'record': 1});
        }
      }
      expect(service.posts(), isEmpty);
    });

    test(
      'tells other records under a key already used apart, with what had been applied',
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).build();
        await sdk.init();
        final first = [for (var i = 0; i < 150; i++) Note('note $i')];
        await sdk.write(first, key: 'P');
        final more = [...first, for (var i = 0; i < 10; i++) Note('new $i')];
        final error = await caught(() => sdk.write(more, key: 'P'));
        expect(error?.code, 'key_reused');
        expect(error?.status, 400);
        expect(
          error?.written,
          const WriteResult(records: 160, created: 0, replayed: 100, pending: 0),
        );
        expect(error?.message, contains('write 2 of 2'));
        expect(service.posts(), hasLength(4));
      },
    );

    test('gives what had been applied with any error once sending has started', () async {
      final sdk = base(FakeService(mailState(), statuses: [200, 200, 200, 200, 401])).build();
      await sdk.init();
      final error = await caught(() => sdk.write([for (var i = 0; i < 150; i++) Note('note $i')]));
      expect(error?.code, 'unauthenticated');
      expect(error?.status, 401);
      expect(
        error?.written,
        const WriteResult(records: 150, created: 100, replayed: 0, pending: 0),
      );
    });

    test(
      "keeps a record's field order and sends numbers, booleans, null, lists and maps",
      () async {
        final service = FakeService(mailState());
        final sdk = base(service).build();
        await sdk.init();
        await sdk.write([
          Note('x', {
            'n': 5,
            'd': 1.5,
            'b': true,
            'z': null,
            'l': [1, 'a'],
            'm': {'k': 'v'},
          }),
        ]);
        final raw = service.posts()[0].raw!;
        expect(
          raw,
          contains('"set":{"text":"x","n":5,"d":1.5,"b":true,"z":null,"l":[1,"a"],"m":{"k":"v"}}'),
        );
      },
    );
  });

  group('writes by source key', () {
    test('declares the key in the draft that creates the slot', () async {
      final service = FakeService(null);
      await base(service, MailProvider([rides])).build().init();
      final body = service.posts()[0].body! as Map<String, Object?>;
      final tables = (body['document']! as Map<String, Object?>)['tables']! as List<Object?>;
      expect((tables[0]! as Map<String, Object?>)['external_key'], ['origin', 'ride_id']);
    });

    test('writes each record by its key, as update, the key fields out of set', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      await sdk.write([Ride('r-1', 12), Note('synced')]);
      final [ridesPost, notesPost] = service.posts();
      expect(ridesPost.body, {
        'sv': 2,
        'ops': [
          {
            'intent': 'update',
            'table': 'mail.rides',
            'external_key': {'origin': 'app', 'ride_id': 'r-1'},
            'set': {'fare': 12},
          },
        ],
      });
      // A table without a key is written as before.
      final op = ((notesPost.body! as Map<String, Object?>)['ops']! as List<Object?>)[0];
      expect(op, {
        'intent': 'insert',
        'table': 'mail.notes',
        'set': {'text': 'synced'},
      });
    });

    test(
      'counts each record by how it ended: created, unchanged, updated, awaiting, skipped',
      () async {
        String id(String ride) => jsonEncode({'origin': 'app', 'ride_id': ride});
        final service = FakeService(
          ridesState(),
          byKey: {id('r-4'): 'pending', id('r-5'): 'skipped'},
        );
        final sdk = base(service, MailProvider([rides, notes])).build();
        await sdk.init();
        final first = await sdk.write([Ride('r-1', 10), Ride('r-2', 20), Ride('r-3', 30)]);
        expect(first, const WriteResult(records: 3, created: 3));
        final again = await sdk.write([
          Ride('r-1', 10),
          Ride('r-2', 21),
          Ride('r-3', 30),
          Ride('r-4', 40),
          Ride('r-5', 50),
          Note('not keyed'),
        ]);
        expect(
          again,
          const WriteResult(
            records: 6,
            created: 1,
            updated: 1,
            unchanged: 2,
            awaiting: 1,
            skipped: 1,
            pending: 1,
          ),
        );
      },
    );

    test('refuses a record without a key field, or with it null, sending nothing', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      final noId = RecordOf('rides', {'origin': 'app', 'fare': 1});
      final missing = await caught(() => sdk.write([Ride('r-1', 1), noId]));
      expect(missing?.code, 'invalid_argument');
      expect(missing?.details, {'table': 'rides', 'record': 1, 'field': 'ride_id'});
      final nulled = await caught(
        () => sdk.write([
          Ride('r-1', 1, {'origin': null}),
        ]),
      );
      expect(nulled?.code, 'invalid_argument');
      expect(nulled?.details, {'table': 'rides', 'record': 0, 'field': 'origin'});
      expect(service.posts(), isEmpty);
    });

    test(
      'refuses two records with the same key in one call, even in different parts, sending nothing',
      () async {
        final service = FakeService(ridesState());
        final sdk = base(service, MailProvider([rides, notes])).build();
        await sdk.init();
        final many = [
          for (var i = 0; i < 150; i++) Ride('r-$i', i),
          // The same key in another normalization form: the service compares text after NFC.
          Ride('café', 1),
          Ride('café', 2),
        ];
        final error = await caught(() => sdk.write(many));
        expect(error?.code, 'invalid_argument');
        expect(error?.details, {
          'table': 'rides',
          'records': [150, 151],
        });
        final twice = await caught(() => sdk.write([Ride('r-1', 1), Ride('r-1', 2)]));
        expect(twice?.details?['records'], [0, 1]);
        expect(service.posts(), isEmpty);
      },
    );

    test('refuses a record with only its key fields, naming it, sending nothing', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      RecordOf keyOnly([Map<String, Object?> extra = const {}]) =>
          RecordOf('rides', {'origin': 'app', 'ride_id': 'r-9', ...extra});
      final error = await caught(() => sdk.write([Ride('r-1', 1), Note('n'), keyOnly()]));
      expect(error?.code, 'invalid_argument');
      expect(error?.status, isNull);
      expect(error?.details, {'table': 'rides', 'record': 2});
      expect(
        error?.message,
        'record 2 (table rides) has only its source key fields: give at least one other field to '
        'write',
      );
      expect(service.posts(), isEmpty);
      // A field set to null is a value to write.
      expect(
        await sdk.write([
          keyOnly({'fare': null}),
        ]),
        const WriteResult(records: 1, created: 1),
      );
    });

    test("names the caller's record when the service refuses an op of a later part", () async {
      final service = FakeService(ridesState(), invalid: -1);
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      // Notes between the rides: a ride's index in the call is not its index in its part.
      final records = <SlotRecord>[
        for (var i = 0; i < 150; i++) ...[Ride('r-$i', i), Note('note $i')],
      ];
      // Ride 130 is op 30 of the second part of rides, and record 260 of the call.
      records[260] = Ride('r-130', -1);
      final error = await caught(() => sdk.write(records));
      expect(error?.code, 'validation_failed');
      expect(error?.status, 422);
      expect(error?.records, [260]);
      expect(error?.details?['details'], [
        {'op': 30, 'table': 'mail.rides', 'field': 'fare', 'code': 'type_mismatch'},
      ]);
      expect(error?.written, const WriteResult(records: 300, created: 100));
      expect(error?.message, contains('write 2 of 4; record 260'));
      expect(service.posts(), hasLength(2));
    });

    test(
      'refuses at init a slot whose table has another key, or a key when none is declared',
      () async {
        final a = await caught(
          () => base(
            FakeService(ridesState(['ride_id'])),
            MailProvider([rides, notes]),
          ).build().init(),
        );
        expect(a?.code, 'schema_mismatch');
        expect(a?.details, {
          'tables': [
            {
              'table': 'rides',
              'externalKey': {
                'declared': ['origin', 'ride_id'],
                'slot': ['ride_id'],
              },
            },
          ],
        });
        ConnectorClient.reset();
        final b = await caught(
          () => base(
            FakeService(ridesState()),
            MailProvider([ridesTable(null), notes]),
          ).build().init(),
        );
        expect(b?.details, {
          'tables': [
            {
              'table': 'rides',
              'externalKey': {
                'declared': null,
                'slot': ['origin', 'ride_id'],
              },
            },
          ],
        });
        // The same fields in another order and ASCII case are the same key.
        ConnectorClient.reset();
        final c = base(
          FakeService(ridesState()),
          MailProvider([
            ridesTable(['RIDE_ID', 'origin']),
            notes,
          ]),
        ).build();
        expect(await c.init(), const InitResult(pending: null));
        expect(c.initialized, isTrue);
      },
    );
  });

  group('revokes by source key', () {
    test(
      "revoke names the caller's record when the service refuses an op of a later part",
      () async {
        final service = FakeService(ridesState(), refuseRevokeOp: 10);
        final sdk = base(service, MailProvider([rides, notes])).build();
        await sdk.init();
        final error = await caught(
          () => sdk.revoke([for (var i = 0; i < 150; i++) Ride('r-$i', 0)]),
        );
        // Part 1 has records 0–99: its op 10 is record 10, refused at once.
        expect(error?.code, 'invalid_argument');
        expect(error?.records, [10]);
        expect(error?.written, const WriteResult(records: 150));
        expect(error?.message, endsWith('(write 1 of 2; record 10)'));
      },
    );

    test(
      "revokes by source key, grouped by table, at most 100 to a write, with the slot's version",
      () async {
        const keyedNotes = TableDefinition(
          name: 'notes',
          description: 'Notes keyed by their text',
          time: TableTime.none,
          fields: [FieldDefinition('text', FieldType.text, 'The note')],
          externalKey: ['text'],
        );
        final state = ridesState();
        final service = FakeService((
          state.$1,
          [
            state.$2[0],
            ('notes', ['text'], ['text']),
          ],
        ));
        final sdk = base(service, MailProvider([rides, keyedNotes])).build();
        await sdk.init();
        // Other fields are ignored; the key fields go in the key's order.
        await sdk.revoke(
          [
            for (var i = 0; i < 150; i++) Ride('r-$i', i, {'note': 'ignored'}),
            Note('old', {'extra': 1}),
          ],
          key: 'del-1',
          task: '清理',
        );
        final posts = service.posts();
        expect(posts.map((p) => p.headers['idempotency-key']), [
          'del-1.revoke.rides.0',
          'del-1.revoke.rides.1',
          'del-1.revoke.notes.0',
        ]);
        expect(
          posts.map((p) => ((p.body! as Map<String, Object?>)['ops']! as List<Object?>).length),
          [100, 50, 1],
        );
        expect(posts.map((p) => p.headers['x-task-id']), ['清理', '清理', '清理']);
        final first = posts[0].body! as Map<String, Object?>;
        expect(first['sv'], 2);
        expect((first['ops']! as List<Object?>)[0], {
          'intent': 'revoke',
          'table': 'mail.rides',
          'external_key': {'origin': 'app', 'ride_id': 'r-0'},
        });
        expect(posts[2].body, {
          'sv': 2,
          'ops': [
            {
              'intent': 'revoke',
              'table': 'mail.notes',
              'external_key': {'text': 'old'},
            },
          ],
        });
      },
    );

    test(
      'revoke without a key sends a new idempotency key each call, and the manifest id as task',
      () async {
        final service = FakeService(ridesState());
        final sdk = base(service, MailProvider([rides, notes])).build();
        await sdk.init();
        await sdk.revoke([Ride('r-1', 1)]);
        await sdk.revoke([Ride('r-1', 1)]);
        final [a, b] = service.posts();
        expect(a.headers['idempotency-key'], isNot(b.headers['idempotency-key']));
        expect(a.headers['x-task-id'], 'com.example.mail');
      },
    );

    test('counts each revoke once: revoked, absent, or replayed', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      await sdk.write([Ride('r-1', 10), Ride('r-2', 20)]);
      final gone = [Ride('r-1', 0), Ride('r-2', 0), Ride('r-3', 0)];
      expect(
        await sdk.revoke(gone, key: 'd'),
        const RevokeResult(records: 3, revoked: 2, absent: 1),
      );
      expect(await sdk.revoke(gone, key: 'd'), const RevokeResult(records: 3, replayed: 3));
      // Already revoked: absent.
      expect(await sdk.revoke([Ride('r-1', 0)]), const RevokeResult(records: 1, absent: 1));
      // Replayed parts count all their ops, the others as the service answered.
      final many = [for (var i = 0; i < 150; i++) Ride('x-$i', 0)];
      await sdk.revoke(many.sublist(0, 100), key: 'm');
      expect(
        await sdk.revoke(many, key: 'm'),
        const RevokeResult(records: 150, absent: 50, replayed: 100),
      );
    });

    test('counts a receipt without revoked as all absent', () async {
      final service = FakeService(
        ridesState(),
        changes: {
          '/v1/writes': (b) {
            final summary = b['external_key_summary'];
            if (summary is! Map<String, Object?>) return b;
            return {
              ...b,
              'external_key_summary': {...summary}..remove('revoked'),
            };
          },
        },
      );
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      await sdk.write([Ride('r-1', 10)]);
      expect(await sdk.revoke([Ride('r-1', 0)]), const RevokeResult(records: 1, absent: 1));
    });

    test('revoke refuses before init, a table not declared, and a table without a source key, '
        'sending nothing', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      expect((await caught(() => sdk.revoke([Ride('r-1', 1)])))?.code, 'not_initialized');
      await sdk.init();
      expect((await caught(() => sdk.revoke([Ride('r-1', 1), Lap()])))?.code, 'unknown_table');
      final unkeyed = await caught(() => sdk.revoke([Ride('r-1', 1), Note('hi')]));
      expect(unkeyed?.code, 'invalid_argument');
      expect(unkeyed?.details, {'table': 'notes', 'record': 1});
      expect(
        (await caught(() => sdk.revoke([Ride('r-1', 1)], task: ' padded ')))?.code,
        'invalid_argument',
      );
      // `<key>.revoke.rides.0` is 257 characters.
      expect(
        (await caught(() => sdk.revoke([Ride('r-1', 1)], key: 'k' * 242)))?.code,
        'invalid_argument',
      );
      expect(service.posts(), isEmpty);
    });

    test('revoke refuses a record without a key field, or with it null, sending nothing', () async {
      final service = FakeService(ridesState());
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      final noId = RecordOf('rides', {'origin': 'app'});
      final missing = await caught(() => sdk.revoke([Ride('r-1', 1), noId]));
      expect(missing?.code, 'invalid_argument');
      expect(missing?.details, {'table': 'rides', 'record': 1, 'field': 'ride_id'});
      final nulled = await caught(
        () => sdk.revoke([
          Ride('r-1', 1, {'origin': null}),
        ]),
      );
      expect(nulled?.code, 'invalid_argument');
      expect(nulled?.details, {'table': 'rides', 'record': 0, 'field': 'origin'});
      expect(service.posts(), isEmpty);
    });

    test('revoke gives the records given with any error once sending has started', () async {
      final sdk = base(
        FakeService(ridesState(), statuses: [200, 200, 200, 200, 401]),
        MailProvider([rides, notes]),
      ).build();
      await sdk.init();
      final error = await caught(() => sdk.revoke([for (var i = 0; i < 150; i++) Ride('r-$i', 0)]));
      expect(error?.code, 'unauthenticated');
      expect(error?.status, 401);
      expect(error?.written, const WriteResult(records: 150));
    });
  });

  group('answers from a later service', () {
    test('a field it does not know, a new status, no pending list: write goes on', () async {
      final service = FakeService(
        mailState(),
        changes: {
          '/v1/writes': (b) => {
            ...b..remove('pending'),
            'status': 'partially_saved',
            'receipt_version': 2,
          },
        },
      );
      final sdk = base(service).build();
      await sdk.init();
      expect(await sdk.write([Note('a')]), const WriteResult(records: 1, created: 1));
    });

    test('an answer to a write by source key without external_key_summary is a bad reply', () async {
      final stripped = FakeService(
        ridesState(),
        changes: {'/v1/writes': (b) => {...b}..remove('external_key_summary')},
      );
      final sdk = base(stripped, MailProvider([rides, notes])).build();
      await sdk.init();
      final error = await caught(() => sdk.write([Ride('r-1', 1)]));
      expect(error?.code, 'bad_reply');
      expect(error?.message, startsWith('the write answer has no external_key_summary'));
      expect((await caught(() => sdk.revoke([Ride('r-1', 0)])))?.code, 'bad_reply');
      // A table without a source key needs none.
      expect(await sdk.write([Note('n')]), const WriteResult(records: 1, created: 1));
    });

    test(
      'a summary without one of its counts, or with one not a whole number, is a bad reply',
      () async {
        for (final summary in <Map<String, Object?>>[
          {'created': 1, 'updated': 0, 'pending': 0, 'skipped': 0},
          {'created': '1', 'updated': 0, 'unchanged': 0, 'pending': 0, 'skipped': 0},
          {'created': 1.5, 'updated': 0, 'unchanged': 0, 'pending': 0, 'skipped': 0},
          {'created': -1, 'updated': 0, 'unchanged': 0, 'pending': 0, 'skipped': 0},
        ]) {
          ConnectorClient.reset();
          final service = FakeService(
            ridesState(),
            changes: {
              '/v1/writes': (b) => {...b, 'external_key_summary': summary},
            },
          );
          final sdk = base(service, MailProvider([rides, notes])).build();
          await sdk.init();
          final error = await caught(() => sdk.write([Ride('r-1', 1)]));
          expect(error?.code, 'bad_reply', reason: '$summary');
        }
      },
    );

    test('a summary with a count it does not know: write goes on, counting the others', () async {
      final service = FakeService(
        ridesState(),
        changes: {
          '/v1/writes': (b) => {
            ...b,
            'external_key_summary': {
              'created': 1,
              'updated': 1.0,
              'unchanged': 0,
              'pending': 0,
              'skipped': 0,
              'moved': 1,
            },
          },
        },
      );
      final sdk = base(service, MailProvider([rides, notes])).build();
      await sdk.init();
      expect(
        await sdk.write([Ride('r-1', 1), Ride('r-2', 2), Ride('r-3', 3)]),
        const WriteResult(records: 3, created: 1, updated: 1),
      );
    });

    test(
      'a catalog without slot_id, timezone or kind, and with fields it does not know: init goes on',
      () async {
        Map<String, Object?> strip(Object? t) => {
          ...(t! as Map<String, Object?>)..remove('kind'),
          'row_count': 3,
        };
        final service = FakeService(
          mailState(),
          changes: {
            '/v1/slots/mail': (b) => {
              ...b,
              'slots': [
                for (final s in b['slots']! as List<Object?>)
                  {
                    ...(s! as Map<String, Object?>)
                      ..remove('slot_id')
                      ..remove('timezone'),
                    'tables': [for (final t in (s as Map)['tables'] as List<Object?>) strip(t)],
                    'owner': 'u_x',
                  },
              ],
            },
            '/v1/slots/mail/tables': (b) => {
              ...b,
              'tables': [for (final t in b['tables']! as List<Object?>) strip(t)],
            },
          },
        );
        final sdk = base(service).build();
        await sdk.init();
        expect(sdk.initialized, isTrue);
      },
    );

    test('a draft answer whose outcome is neither applied nor pending is a bad reply', () async {
      for (final outcome in ['queued', null]) {
        ConnectorClient.reset();
        final service = FakeService(
          null,
          changes: {
            '/v1/drafts': (b) => {...b, 'outcome': outcome},
          },
        );
        final error = await caught(() => base(service).build().init());
        expect(error?.code, 'bad_reply', reason: '$outcome');
        expect(error?.message, 'the draft answer has no draft or outcome');
      }
      // Adding to a slot: not taken for a draft waiting for the user.
      ConnectorClient.reset();
      final grow = FakeService(
        (
          3,
          [
            ('messages', ['message_id', 'received_at', 'subject'], null),
          ],
        ),
        changes: {
          '/v1/drafts': (b) => {...b, 'outcome': 'queued'},
        },
      );
      final sdk = base(grow).build();
      expect((await caught(sdk.init))?.code, 'bad_reply');
      expect(sdk.pending, isNull);
      expect(sdk.initialized, isFalse);
    });
  });
}
