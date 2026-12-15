// The internal HTTP client against a fake service: as connector-ts's saveslot-client.test.ts.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:saveslot_connector/saveslot_connector.dart';
import 'package:saveslot_connector/src/saveslot_client.dart';
import 'package:test/test.dart';

import 'fake.dart';

const credential = 'sk_conn_fictional';
const saved = '{"status":"saved","sv":2,"seq":7,"ops":[],"pending":[]}';

String slotJson(String slot, {List<String> tables = const ['messages'], bool withZone = true}) =>
    jsonEncode({
      'slot': slot,
      'slot_id': 'sl_$slot',
      'sv': 2,
      if (withZone) 'timezone': 'Asia/Shanghai',
      'tables': [
        for (final t in tables) {'table': t, 'kind': 'base', 'description': ''},
      ],
    });

class Fake {
  final seen = <Seen>[];
  final waits = <Duration>[];
  late final SaveslotClient client;

  Fake(
    Answer Function(Seen) route, {
    List<Answer> answers = const [],
    String credential = credential,
    Map<String, String> headers = const {},
  }) {
    final queue = [...answers];
    client = SaveslotClient(
      baseUrl: 'https://saveslot.example.com/base',
      credential: credential,
      httpClient: fakeHttp(seen, (s) => queue.isNotEmpty ? queue.removeAt(0) : route(s)),
      sleep: (d) async => waits.add(d),
      headers: headers,
    );
  }
}

Future<SaveslotException?> caught(Future<Object?> Function() f) async {
  try {
    await f();
  } on SaveslotException catch (e) {
    return e;
  }
  return null;
}

void main() {
  test(
    'reads one slot over every page of its tables, under the base path, with the credential',
    () async {
      Reply page(List<String> tables, String? next) => Reply(
        200,
        '{"level":"list","total":1,"slots":[${slotJson('mail', tables: tables)}]'
        '${next == null ? '' : ',"next_cursor":"$next"'}}',
      );
      final fake = Fake(
        (_) => Reply(500),
        answers: [
          page(['a', 'b'], 'c2'),
          page(['c'], null),
        ],
      );
      final slot = await fake.client.getSlot('mail');
      expect(slot?.tables.map((t) => t.$1), ['a', 'b', 'c']);
      expect(slot?.timezone, 'Asia/Shanghai');
      expect(fake.seen.map((s) => s.path), [
        '/base/v1/slots/mail',
        '/base/v1/slots/mail?cursor=c2',
      ]);
      expect(fake.seen[0].headers['authorization'], 'Bearer $credential');
    },
  );

  test(
    'a slot the credential cannot see is null, one with no time zone is read, one with no version '
    'is a bad reply',
    () async {
      final missing = Fake((_) => Reply(404, '{"error":{"code":"not_found"}}'));
      expect(await missing.client.getSlot('mail'), isNull);
      // The SDK does not use the time zone: a service without it is still read.
      final zoneless = Fake(
        (_) =>
            Reply(200, '{"level":"list","total":1,"slots":[${slotJson('mail', withZone: false)}]}'),
      );
      final slot = await zoneless.client.getSlot('mail');
      expect(slot?.slot, 'mail');
      expect(slot?.timezone, '');
      // The version is sent back with every write: without it the SDK cannot work.
      final noVersion = slotJson('mail').replaceFirst('"sv":2,', '');
      final bad = Fake((_) => Reply(200, '{"level":"list","total":1,"slots":[$noVersion]}'));
      expect((await caught(() => bad.client.getSlot('mail')))?.code, 'bad_reply');
    },
  );

  test('reads tables ten at a time', () async {
    final names = [for (var i = 0; i < 12; i++) 't$i'];
    final fake = Fake((req) {
      final asked = Uri.parse('https://x${req.path}').queryParameters['tables']!.split(',');
      return Reply(
        200,
        jsonEncode({
          'level': 'table',
          'tables': [
            for (final t in asked)
              {
                'table': t,
                'slot': 'mail',
                'sv': 2,
                'kind': 'base',
                'fields': [
                  {'name': 'message_id'},
                ],
              },
          ],
        }),
      );
    });
    final tables = await fake.client.getTables('mail', names);
    expect(tables, hasLength(12));
    expect(
      (tables[0].slot, tables[0].table, tables[0].sv, tables[0].kind),
      ('mail', 't0', 2, 'base'),
    );
    expect(tables[0].fields, ['message_id']);
    expect(fake.seen, hasLength(2));
  });

  test('writes with an idempotency key and a task', () async {
    final fake = Fake((_) => Reply(200, saved));
    final request = {
      'sv': 2,
      'ops': [
        {'intent': 'insert', 'table': 'mail.messages', 'set': <String, Object?>{}},
      ],
    };
    final receipt = await fake.client.write(request, idempotencyKey: 'k1', task: 'mail-sync');
    expect(receipt.status, 'saved');
    expect(fake.seen[0].body, request);
    expect(fake.seen[0].headers['idempotency-key'], 'k1');
    expect(fake.seen[0].headers['x-task-id'], 'mail-sync');
  });

  test('a write answer needs a status that is saved or pending', () async {
    final request = {
      'sv': 2,
      'ops': [
        {'intent': 'insert', 'table': 'mail.messages', 'set': <String, Object?>{}},
      ],
    };
    for (final body in [
      '{"sv":2,"ops":[],"pending":[]}',
      '{"status":"partially_saved","pending":[]}',
      '{"status":1}',
    ]) {
      final error = await caught(() => Fake((_) => Reply(200, body)).client.write(request));
      expect(error?.code, 'bad_reply', reason: body);
      expect(error?.message, 'the write answer has no status');
    }
    for (final status in ['saved', 'pending']) {
      final fake = Fake((_) => Reply(200, '{"status":"$status","pending":[]}'));
      expect((await fake.client.write(request)).status, status);
    }
  });

  test(
    'the first answer to a write with ops by source key needs external_key_summary, a replayed '
    'one does not',
    () async {
      final keyed = {
        'sv': 2,
        'ops': [
          {
            'intent': 'update',
            'table': 'mail.rides',
            'external_key': {'ride_id': 'r-1'},
            'set': {'fare': 1},
          },
        ],
      };
      Map<String, Object?> answer(Map<String, Object?> extra) => {
        ...jsonDecode(saved) as Map<String, Object?>,
        ...extra,
      };
      final bare = Fake((_) => Reply(200, saved));
      final error = await caught(() => bare.client.write(keyed));
      expect(error?.code, 'bad_reply');
      expect(error?.message, 'the write answer has no external_key_summary');
      final counted = Fake(
        (_) => Reply(
          200,
          jsonEncode(
            answer({
              'external_key_summary': {
                'created': 1,
                'updated': 0,
                'unchanged': 0,
                'pending': 0,
                'skipped': 0,
              },
            }),
          ),
        ),
      );
      expect((await counted.client.write(keyed)).summary?.length, 5);
      final replayed = Fake((_) => Reply(200, jsonEncode(answer({'replayed': true}))));
      expect((await replayed.client.write(keyed)).replayed, isTrue);
    },
  );

  test('a draft answer needs a draft, and an outcome that is applied or pending', () async {
    for (final body in [
      '{"draft":"dr_1"}',
      '{"draft":"dr_1","outcome":"queued"}',
      '{"outcome":"applied"}',
    ]) {
      final error = await caught(() => Fake((_) => Reply(200, body)).client.submitDraft({}));
      expect(error?.code, 'bad_reply', reason: body);
      expect(error?.message, 'the draft answer has no draft or outcome');
    }
    for (final outcome in ['applied', 'pending']) {
      final fake = Fake((_) => Reply(200, '{"draft":"dr_1","outcome":"$outcome"}'));
      expect((await fake.client.submitDraft({})).outcome, outcome);
    }
  });

  test(
    'sends a task in any Unicode as UTF-8 bytes, and refuses a key it cannot send before sending',
    () async {
      final fake = Fake((_) => Reply(200, saved));
      await fake.client.write({'ops': <Object?>[]}, task: '整理账单 · 🧾');
      expect(fake.seen[0].headers['x-task-id'], '整理账单 · 🧾');
      expect(utf8Header('é'), 'Ã©');
      expect(
        (await caught(() => fake.client.write({'ops': <Object?>[]}, task: 'a\nb')))?.code,
        'invalid_argument',
      );
      expect(
        (await caught(
          () => fake.client.write({'ops': <Object?>[]}, idempotencyKey: 'k' * 257),
        ))?.code,
        'invalid_argument',
      );
      expect(fake.seen, hasLength(1));
    },
  );

  test('on dart:io, sends an ASCII header as it is, and refuses any other at once', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final heads = <String>[];
    server.listen((socket) {
      final bytes = <int>[];
      socket.listen((chunk) {
        bytes.addAll(chunk);
        // Answer once the whole request is in: the head, then Content-Length bytes of body.
        final text = latin1.decode(bytes);
        final end = text.indexOf('\r\n\r\n');
        if (end == -1) return;
        final length = RegExp(r'content-length: (\d+)', caseSensitive: false).firstMatch(text);
        if (bytes.length < end + 4 + int.parse(length?.group(1) ?? '0')) return;
        heads.add(text.substring(0, end).toLowerCase());
        const body = '{"status":"saved","sv":2,"ops":[],"pending":[]}';
        socket.add(
          latin1.encode(
            'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${body.length}\r\n'
            'Connection: close\r\n\r\n$body',
          ),
        );
        socket.close();
      });
    });
    final waits = <Duration>[];
    final client = SaveslotClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      credential: credential,
      sleep: (d) async => waits.add(d),
    );
    await client.write({'ops': <Object?>[]}, task: 'mail-sync');
    expect(heads.single, contains('x-task-id: mail-sync'));
    final error = await caught(() => client.write({'ops': <Object?>[]}, task: '整理账单'));
    expect(error?.code, 'invalid_argument');
    expect(error?.status, isNull);
    expect(heads, hasLength(1));
    expect(waits, isEmpty);
    await server.close();
  });

  test('an extra header that cannot be sent is refused at once, not tried again', () async {
    final fake = Fake((_) => Reply(200, '{}'), headers: {'x-trace': 'a\r\nb'});
    expect((await caught(() => fake.client.getSlot('mail')))?.code, 'invalid_argument');
    expect(fake.seen, isEmpty);
  });

  test(
    'a credential that cannot be sent is an invalid_argument with no cause quoting it',
    () async {
      final fake = Fake((_) => Reply(200, '{}'), credential: 'slt_secret\nline2');
      final error = await caught(() => fake.client.getSlot('mail'));
      expect(error?.code, 'invalid_argument');
      expect(error?.details, {'header': 'Authorization'});
      expect(error?.cause, isNull);
      expect(error?.message, isNot(contains('secret')));
      expect(fake.seen, isEmpty);
    },
  );

  test('tries again after 503 as Retry-After says, under the same key', () async {
    final fake = Fake(
      (_) => Reply(200, saved),
      answers: [
        Reply(503, '', {'retry-after': '2'}),
      ],
    );
    await fake.client.write({'ops': <Object?>[]}, idempotencyKey: 'k1');
    expect(fake.waits, [const Duration(seconds: 2)]);
    expect(fake.seen.map((s) => s.headers['idempotency-key']), ['k1', 'k1']);
  });

  test('waits at most maxWait, whatever Retry-After says', () async {
    final fake = Fake(
      (_) => Reply(200, saved),
      answers: [
        Reply(429, '', {'retry-after': '86400'}),
      ],
    );
    await fake.client.write({'ops': <Object?>[]});
    expect(fake.waits, [maxWait]);
  });

  test("gives the service's error code, and never the credential", () async {
    final fake = Fake(
      (_) => Reply(401, '{"error":{"code":"unauthenticated","message":"the token is not valid"}}'),
    );
    final error = await caught(() => fake.client.getSlot('mail'));
    expect(error?.code, 'unauthenticated');
    expect(error?.status, 401);
    expect(error?.message, isNot(contains(credential)));
  });

  test('gives up as unreachable after the retries', () async {
    final fake = Fake((_) => Fail());
    expect((await caught(() => fake.client.getSlot('mail')))?.code, 'unreachable');
    expect(fake.seen, hasLength(5));
  });

  test('refuses a bad base URL and an empty credential', () async {
    expect(
      (await caught(() async => SaveslotClient(baseUrl: 'not a url', credential: 'x')))?.code,
      'invalid_config',
    );
    expect(
      (await caught(
        () async => SaveslotClient(baseUrl: 'https://saveslot.example.com', credential: ''),
      ))?.code,
      'invalid_config',
    );
  });

  test('reads Retry-After as seconds or an HTTP date', () {
    expect(retryAfter('3'), const Duration(seconds: 3));
    expect(retryAfter('Wed, 21 Oct 2015 07:28:00 GMT'), Duration.zero);
    expect(retryAfter('soon'), isNull);
    // A wait too long for a Duration is still a long wait, capped by the caller like any other.
    expect(retryAfter('1e16')! > maxWait, isTrue);
  });

  test(
    'on dart:io, with its own HTTP client, refuses a header value outside ASCII before connecting',
    () async {
      final waits = <Duration>[];
      // Nothing listens on port 1: a request that went out would be retried, then unreachable.
      final client = SaveslotClient(
        baseUrl: 'http://127.0.0.1:1',
        credential: credential,
        sleep: (d) async => waits.add(d),
      );
      final error = await caught(() => client.write({'ops': <Object?>[]}, task: '整理账单'));
      expect(error?.code, 'invalid_argument');
      expect(error?.details?['header'], 'x-task-id');
      expect(waits, isEmpty);
    },
    testOn: 'vm',
  );
}
