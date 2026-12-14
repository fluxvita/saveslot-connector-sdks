// `ConnectorClient`: the SDK's one public entry. It is made only through its builder, which takes
// the connector's manifest, its credential, the service's address and the developer's
// `ConnectorProvider`. `build()` makes the one instance of the process; any file reaches it with
// `ConnectorClient.instance`. It holds the internal `SaveslotClient` and does every saveslot
// operation through it: at `init` it creates the slot the provider declares when it does not exist
// and checks it when it does, `write` turns the developer's `SlotRecord`s into writes: inserts,
// or writes by source key for a table that declares one, and `revoke` tells that the source deleted
// records, by source key.

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'errors.dart';
import 'manifest.dart';
import 'record.dart';
import 'saveslot_client.dart';
import 'schema.dart';

/// This SDK's version, sent in `User-Agent`.
const String sdkVersion = '0.1.0';

/// Ops in one write: more records go in several writes.
const int recordsPerWrite = 100;

/// The characters of a bearer token (RFC 6750 §2.1, `b64token`).
final RegExp _token = RegExp(r'^[A-Za-z0-9\-._~+/]+=*$');

/// Drafts sent again when another one changed the slot first (`draft_outdated`), before giving up.
const int _draftAttempts = 3;

/// A draft adding to the slot that waits for the user's confirmation, and the tables it adds to.
class PendingDraft {
  /// The draft's ID.
  final String draft;

  /// The declared tables the draft adds, or adds fields to: not written to until it applies.
  final List<String> tables;

  const PendingDraft({required this.draft, required this.tables});

  @override
  bool operator ==(Object other) =>
      other is PendingDraft &&
      other.draft == draft &&
      other.tables.length == tables.length &&
      [for (var i = 0; i < tables.length; i++) other.tables[i] == tables[i]].every((same) => same);

  @override
  int get hashCode => Object.hash(draft, Object.hashAll(tables));

  @override
  String toString() => 'PendingDraft(draft: $draft, tables: $tables)';
}

/// What `init` found.
class InitResult {
  /// A draft `init` sent to add tables or optional fields, still waiting for the user's
  /// confirmation; `null` when none waits. Its tables are not written to until it applies: call
  /// `init()` again to find out.
  final PendingDraft? pending;

  const InitResult({required this.pending});

  @override
  bool operator ==(Object other) => other is InitResult && other.pending == pending;

  @override
  int get hashCode => pending.hashCode;

  @override
  String toString() => 'InitResult(pending: $pending)';
}

/// Declared optional fields one of the slot's tables lacks.
typedef _MissingFields = ({TableDefinition declared, TableInfo info, List<FieldDefinition> fields});

/// How a slot differs from what `defineSchema` declares.
class _Difference {
  /// The declared tables the slot has, as it has them.
  final List<TableInfo> infos;

  /// Declared tables the slot lacks.
  final List<TableDefinition> missingTables;

  /// Declared optional fields the slot's tables lack.
  final List<_MissingFields> missingFields;

  /// What cannot be added: required fields the slot lacks, another source key.
  final List<Map<String, Object?>> problems;

  const _Difference(this.infos, this.missingTables, this.missingFields, this.problems);
}

class ConnectorClient {
  static ConnectorClient? _instance;

  /// The connector's manifest, as set on the builder.
  final ConnectorManifest manifest;
  final ConnectorProvider _provider;
  final SaveslotClient _client;

  /// The declared tables as the service has them, by lower-case name.
  final Map<String, TableInfo> _tables = {};

  /// The source key of each declared table that has one, as declared, by lower-case name.
  final Map<String, List<String>> _keys = {};
  bool _initialized = false;
  Future<InitResult>? _initializing;

  /// A draft adding to the slot, sent by this instance, that waits for the user's confirmation.
  PendingDraft? _pending;

  ConnectorClient._(this.manifest, this._provider, this._client);

  /// Starts setting up the SDK.
  static ConnectorClientBuilder builder() => ConnectorClientBuilder._();

  /// The instance `build()` made, from any file: `ConnectorClient.instance.write(records)`.
  /// Throws `not_built` before `build()`. (connector-ts calls it `with()`, a reserved word in
  /// Dart.)
  static ConnectorClient get instance =>
      _instance ??
      (throw const SaveslotException(
        'not_built',
        'build the SDK first: ConnectorClient.builder()…build()',
      ));

  /// Forgets the instance, so the SDK can be built again (with other settings, or in tests).
  static void reset() => _instance = null;

  static ConnectorClient _create(
    ConnectorManifest manifest,
    ConnectorProvider provider,
    SaveslotClient client,
  ) {
    if (_instance != null) {
      throw const SaveslotException(
        'already_built',
        'the SDK is built once per process: use ConnectorClient.instance, or ConnectorClient.reset() first',
      );
    }
    return _instance = ConnectorClient._(manifest, provider, client);
  }

  /// Whether `init` has succeeded.
  bool get initialized => _initialized;

  /// Gets the connector ready:
  /// 1. asks the provider for its slot and tables (`defineSchema`);
  /// 2. reads the slot, which also checks that the service answers and accepts the credential;
  /// 3. when the slot does not exist, creates it with all its tables in one schema draft (the
  ///    credential needs `saveslot.schema` and must not be limited to other slots);
  /// 4. when the slot exists and lacks declared tables, or declared optional fields of its tables,
  ///    adds them in one schema draft on the slot's current schema (`base_version`), listing only
  ///    the tables it adds or adds fields to, each as the slot has it with the new fields after its
  ///    own (the credential needs `saveslot.schema`). When another draft changed the slot first, it
  ///    reads the slot again and drafts again on that;
  /// 5. checks that every declared table is there with the declared fields and the declared source
  ///    key (none when none is declared), and throws `schema_mismatch` when not, changing nothing.
  ///    It compares names only, not field types or whether a field is required: a field of another
  ///    type in an existing slot shows at `write`, as the service's refusal.
  ///
  /// Only new tables and new optional fields are added. A declared field the slot lacks that is
  /// required, a source key other than the slot's, and every other difference are
  /// `schema_mismatch`, found before anything is sent: declare what the slot has, or write to a new
  /// slot. A service that refuses `labels` (the service itself: only connector-core keeps them)
  /// gets the draft again without them.
  ///
  /// A creation that waits for the user's confirmation throws `schema_pending`. A draft adding to
  /// the slot that waits for it (the service asks for it when a field is added to a table that has
  /// rows) does not: `init` completes with it in [InitResult.pending], the tables it adds to are
  /// not written to (`write` and `revoke` throw `schema_pending`), and the other tables are written
  /// as usual. Calling `init` again reads the slot again, without sending the draft again, and
  /// clears [pending] once it applied.
  ///
  /// Every other operation refuses with `not_initialized` until this has succeeded. Calling it
  /// again after it succeeded, with nothing pending, does nothing; after it failed, it starts
  /// again. Calls made at once share one attempt.
  Future<InitResult> init() {
    if (_initialized && _pending == null) return Future.value(const InitResult(pending: null));
    return _initializing ??= () async {
      try {
        final schema = _provider.defineSchema(SchemaBuilder()).declared();
        await _createIfMissing(schema);
        await _loadTables(schema, await _growIfNeeded(schema));
        _initialized = true;
        return InitResult(pending: _pending);
      } finally {
        _initializing = null;
      }
    }();
  }

  /// A draft adding to the slot that waits for the user's confirmation, or `null`.
  PendingDraft? get pending => _pending;

  /// Writes records grouped by table, at most [recordsPerWrite] to a write. Before sending
  /// anything, throws `unknown_table` for a table `defineSchema` did not declare, or
  /// `invalid_argument` for a key, task or record that cannot be sent (a record with a value JSON
  /// cannot carry, such as NaN or an infinity; a record of a table with a source key that lacks a
  /// key field or has it null; two records of one table with the same source key). Once sending
  /// has started, an error carries `written`: what this call had applied before it (`key_reused`
  /// when the service refused a part because its key was used with other records).
  ///
  /// A record of a table without a source key is a new row: writing it again adds it again, unless
  /// the call is repeated with the same [key] within 24 hours. A record of a table with a source
  /// key is written by that key: the first time it adds a row, later it updates that row with what
  /// changed since it was last delivered, and writing it again unchanged records nothing. A change
  /// the user made in saveslot is not overwritten: the source's change waits for the user
  /// (`awaiting`). A row the user revoked is not written back (`skipped`).
  ///
  /// [key] names this write: the same records written again under the same key within 24 hours
  /// are applied once, and come back counted in `replayed`. Each part sends `<key>.<table>.<n>`
  /// as its idempotency key, at most 256 characters. A retry must send the same records in the
  /// same order under the same key. [task] is `X-Task-Id`; it defaults to the manifest's `id`.
  Future<WriteResult> write(List<SlotRecord> records, {String? key, String? task}) async {
    _ready();
    final byTable = <TableInfo, List<Map<String, Object?>>>{};
    // Per table: the index in the call of the record each op is made from.
    final indexes = <TableInfo, List<int>>{};
    // Per keyed table: each source key seen in this call, and the record that had it first.
    final seenKeys = <TableInfo, Map<String, int>>{};
    for (final (index, record) in records.indexed) {
      final name = record.table();
      _checkNotWaiting(name);
      final info = _tables[name.toLowerCase()];
      if (info == null) {
        throw SaveslotException('unknown_table', 'the connector did not declare a table $name');
      }
      final fields = _fieldsJson(record.fields(), name, index, finite: true);
      final key = _keys[name.toLowerCase()];
      if (key != null) {
        final seen = seenKeys[info] ??= {};
        final id = _keyOf(fields, key, name, index);
        final first = seen[id];
        if (first != null) {
          throw SaveslotException(
            'invalid_argument',
            'records $first and $index (table $name) have the same source key: send each record '
                'once in a write',
            details: {
              'table': name,
              'records': [first, index],
            },
          );
        }
        seen[id] = index;
      }
      (byTable[info] ??= []).add(fields);
      (indexes[info] ??= []).add(index);
    }
    final writeTask = task ?? manifest.id;
    checkHeaderText('X-Task-Id', writeTask);
    // Every part and its key first, every key checked, so nothing is sent when one is unusable.
    final parts = <(TableInfo, List<Object?>, String?, List<int>)>[];
    for (final MapEntry(key: info, value: fields) in byTable.entries) {
      final table = '${info.slot}.${info.table}';
      final tableKey = _keys[info.table.toLowerCase()];
      final ops = [
        for (final set in fields)
          tableKey == null
              ? {'intent': 'insert', 'table': table, 'set': set}
              : _keyedUpdate(table, tableKey, set),
      ];
      for (var from = 0, n = 0; from < ops.length; from += recordsPerWrite, n++) {
        final partKey = key == null ? null : '$key.${info.table}.$n';
        if (partKey != null) checkHeaderText('Idempotency-Key', partKey);
        final end = from + recordsPerWrite < ops.length ? from + recordsPerWrite : ops.length;
        parts.add((info, ops.sublist(from, end), partKey, indexes[info]!.sublist(from, end)));
      }
    }
    var created = 0, updated = 0, unchanged = 0, awaiting = 0, skipped = 0;
    var replayed = 0;
    var pending = 0;
    WriteResult result() => WriteResult(
      records: records.length,
      created: created,
      updated: updated,
      unchanged: unchanged,
      awaiting: awaiting,
      skipped: skipped,
      replayed: replayed,
      pending: pending,
    );
    for (final (n, (info, ops, partKey, opIndexes)) in parts.indexed) {
      WriteReceipt receipt;
      try {
        receipt = await _client.write(
          {'sv': info.sv, 'ops': ops},
          idempotencyKey: partKey,
          task: writeTask,
        );
      } on SaveslotException catch (e) {
        throw _partError(e, result(), n, parts.length, opIndexes);
      }
      if (receipt.replayed) {
        replayed += ops.length;
      } else if (_keys.containsKey(info.table.toLowerCase())) {
        final c = _keyedOutcomes(receipt);
        created += c['created']!;
        updated += c['updated']!;
        unchanged += c['unchanged']!;
        awaiting += c['pending']!;
        skipped += c['skipped']!;
      } else {
        created += ops.length;
      }
      pending += receipt.pending;
    }
    return result();
  }

  /// Tells that the source deleted these records: one revoke by source key for each, grouped by
  /// table, at most [recordsPerWrite] to a write. Each record names its table and the values of
  /// the table's source key (other fields are ignored). Only tables that declare a source key can
  /// be revoked from. connector-core takes revokes by source key; the service does not yet and
  /// refuses them.
  ///
  /// Before sending anything, throws `unknown_table` for a table `defineSchema` did not declare,
  /// or `invalid_argument` for a record of a table without a source key, a record that lacks a key
  /// field or has it null, or a key or task that cannot be sent. Once sending has started, an
  /// error carries `written`, as for [write]; it counts only `records`.
  ///
  /// [key] makes a retry safe, as for [write]. Each part sends `<key>.revoke.<table>.<n>` as its
  /// idempotency key. A record that was not there, or already revoked, is counted in `absent`.
  /// [task] is `X-Task-Id`: what the revoke is part of; it defaults to the manifest's `id`.
  Future<RevokeResult> revoke(List<SlotRecord> records, {String? key, String? task}) async {
    _ready();
    final byTable = <TableInfo, List<Map<String, Object?>>>{};
    // Per table: the index in the call of the record each op is made from.
    final indexes = <TableInfo, List<int>>{};
    for (final (index, record) in records.indexed) {
      final name = record.table();
      _checkNotWaiting(name);
      final info = _tables[name.toLowerCase()];
      if (info == null) {
        throw SaveslotException('unknown_table', 'the connector did not declare a table $name');
      }
      final tableKey = _keys[name.toLowerCase()];
      if (tableKey == null) {
        throw SaveslotException(
          'invalid_argument',
          'record $index (table $name): only a table with a source key can be revoked from',
          details: {'table': name, 'record': index},
        );
      }
      final fields = _fieldsJson(
        {
          for (final e in record.fields().entries)
            if (tableKey.contains(e.key)) e.key: e.value,
        },
        name,
        index,
      );
      _keyOf(fields, tableKey, name, index);
      (byTable[info] ??= []).add({
        'intent': 'revoke',
        'table': '${info.slot}.${info.table}',
        'external_key': {for (final f in tableKey) f: fields[f]},
      });
      (indexes[info] ??= []).add(index);
    }
    final revokeTask = task ?? manifest.id;
    checkHeaderText('X-Task-Id', revokeTask);
    // Every part and its key first, every key checked, so nothing is sent when one is unusable.
    final parts = <(TableInfo, List<Object?>, String?, List<int>)>[];
    for (final MapEntry(key: info, value: ops) in byTable.entries) {
      for (var from = 0, n = 0; from < ops.length; from += recordsPerWrite, n++) {
        final partKey = key == null ? null : '$key.revoke.${info.table}.$n';
        if (partKey != null) checkHeaderText('Idempotency-Key', partKey);
        final end = from + recordsPerWrite < ops.length ? from + recordsPerWrite : ops.length;
        parts.add((info, ops.sublist(from, end), partKey, indexes[info]!.sublist(from, end)));
      }
    }
    var revoked = 0, absent = 0, replayed = 0;
    for (final (n, (info, ops, partKey, opIndexes)) in parts.indexed) {
      WriteReceipt receipt;
      try {
        receipt = await _client.write(
          {'sv': info.sv, 'ops': ops},
          idempotencyKey: partKey,
          task: revokeTask,
        );
      } on SaveslotException catch (e) {
        throw _partError(e, WriteResult(records: records.length), n, parts.length, opIndexes);
      }
      if (receipt.replayed) {
        replayed += ops.length;
      } else {
        final count = _revokedCount(receipt);
        revoked += count;
        absent += ops.length - count;
      }
    }
    return RevokeResult(
      records: records.length,
      revoked: revoked,
      absent: absent,
      replayed: replayed,
    );
  }

  Future<void> _createIfMissing(DeclaredSchema schema) async {
    if (await _client.getSlot(schema.slot) != null) return;
    final receipt = await _submit(newSlotDocument(schema));
    if (receipt.outcome != 'applied') {
      throw SaveslotException(
        'schema_pending',
        "creating the slot ${schema.slot} waits for the user's confirmation",
        details: {'draft': receipt.draft, 'outcome': ?receipt.outcome},
      );
    }
  }

  /// A schema draft; without labels when the service refuses them.
  Future<DraftReceipt> _submit(Map<String, Object?> document) async {
    try {
      return await _client.submitDraft(document, task: manifest.id);
    } on SaveslotException catch (e) {
      // The service itself keeps no labels (only connector-core does) and refuses the key: the
      // draft is sent without them.
      if (!_refusesLabels(e)) rethrow;
      return _client.submitDraft(withoutLabels(document), task: manifest.id);
    }
  }

  /// Adds the declared tables, and the declared optional fields of its tables, that the slot
  /// lacks, in one draft on its current schema. Anything else that differs is `schema_mismatch`,
  /// before anything is sent. Not sent again while a draft this instance sent waits for the user.
  /// The slot as last read, when no draft was applied since: what [_loadTables] takes.
  Future<_Difference?> _growIfNeeded(DeclaredSchema schema) async {
    for (var attempt = 1; ; attempt++) {
      final diff = await _compare(schema);
      if (diff.problems.isNotEmpty) throw _mismatch(schema.slot, diff.problems);
      if (diff.missingTables.isEmpty && diff.missingFields.isEmpty) {
        _pending = null;
        return diff;
      }
      if (_pending != null) return diff;
      final document = (await _client.getSchema(schema.slot)).document;
      final tables = [
        for (final t in document['tables']! as List<Object?>)
          if (t is Map<String, Object?>) t,
      ];
      final listed = <Map<String, Object?>>[];
      for (final (declared: _, :info, :fields) in diff.missingFields) {
        final table = tables.where((t) {
          final name = t['name'];
          return name is String && name.toLowerCase() == info.table.toLowerCase();
        }).firstOrNull;
        final had = table?['fields'];
        if (table == null || had is! List<Object?>) {
          throw SaveslotException(
            'bad_reply',
            'the schema of the slot ${schema.slot} has no table ${info.table}',
          );
        }
        listed.add({
          ...table,
          'fields': [...had, for (final f in fields) fieldDocument(f)],
        });
      }
      for (final t in diff.missingTables) {
        listed.add(tableDocument(t));
      }
      DraftReceipt receipt;
      try {
        receipt = await _submit({...document, 'tables': listed});
      } on SaveslotException catch (e) {
        // Another draft changed the slot since it was read (another installation of the connector
        // adding the same): read it again, and draft again on what it has now.
        if (attempt < _draftAttempts && _changedMeanwhile(e)) continue;
        rethrow;
      }
      if (receipt.outcome == 'applied') return null;
      _pending = PendingDraft(
        draft: receipt.draft,
        tables: [
          for (final m in diff.missingFields) m.declared.name,
          for (final t in diff.missingTables) t.name,
        ],
      );
      return diff;
    }
  }

  /// How the slot differs from what `defineSchema` declares: what can be added (declared tables
  /// it lacks, declared optional fields its tables lack) and what cannot (`problems`).
  Future<_Difference> _compare(DeclaredSchema schema) async {
    final slot = await _client.getSlot(schema.slot);
    if (slot == null) {
      throw SaveslotException(
        'schema_mismatch',
        'the slot ${schema.slot} cannot be read',
        details: {'slot': schema.slot},
      );
    }
    bool has(String name) => slot.tables.any((t) => t.$1.toLowerCase() == name.toLowerCase());
    final present = schema.tables.where((t) => has(t.name)).map((t) => t.name).toList();
    final infos = await _client.getTables(schema.slot, present);
    final missingTables = <TableDefinition>[];
    final missingFields = <_MissingFields>[];
    final problems = <Map<String, Object?>>[];
    for (final declared in schema.tables) {
      final info = infos
          .where((i) => i.table.toLowerCase() == declared.name.toLowerCase())
          .firstOrNull;
      if (info == null) {
        missingTables.add(declared);
        continue;
      }
      final have = info.fields.map((f) => f.toLowerCase()).toSet();
      final missing = [
        for (final f in declared.fields)
          if (!have.contains(f.name.toLowerCase())) f,
      ];
      final required = [
        for (final f in missing)
          if (f.required == true) f.name,
      ];
      if (required.isNotEmpty) {
        problems.add({'table': declared.name, 'missingFields': required, 'required': true});
      }
      final optional = [
        for (final f in missing)
          if (f.required != true) f,
      ];
      if (optional.isNotEmpty) {
        missingFields.add((declared: declared, info: info, fields: optional));
      }
      if (!_sameFields(declared.externalKey, info.externalKey)) {
        problems.add({
          'table': declared.name,
          'externalKey': {'declared': declared.externalKey, 'slot': info.externalKey},
        });
      }
    }
    return _Difference(infos, missingTables, missingFields, problems);
  }

  /// Takes the slot's tables ([read], or read now), once nothing that cannot wait differs.
  Future<void> _loadTables(DeclaredSchema schema, _Difference? read) async {
    final diff = read ?? await _compare(schema);
    final waiting = {for (final t in _pending?.tables ?? const <String>[]) t.toLowerCase()};
    final problems = [...diff.problems];
    for (final t in diff.missingTables) {
      if (!waiting.contains(t.name.toLowerCase())) problems.add({'table': t.name, 'missing': true});
    }
    for (final (:declared, info: _, :fields) in diff.missingFields) {
      if (!waiting.contains(declared.name.toLowerCase())) {
        problems.add({
          'table': declared.name,
          'missingFields': [for (final f in fields) f.name],
        });
      }
    }
    if (problems.isNotEmpty) throw _mismatch(schema.slot, problems);
    _tables
      ..clear()
      ..addEntries(diff.infos.map((i) => MapEntry(i.table.toLowerCase(), i)));
    _keys
      ..clear()
      ..addEntries([
        for (final t in schema.tables)
          if (t.externalKey case final key?) MapEntry(t.name.toLowerCase(), key),
      ]);
  }

  /// `schema_pending` for a table a draft waiting for the user adds, or adds fields to.
  void _checkNotWaiting(String table) {
    final pending = _pending;
    if (pending == null) return;
    if (!pending.tables.any((t) => t.toLowerCase() == table.toLowerCase())) return;
    throw SaveslotException(
      'schema_pending',
      'the table $table is not written to until the draft adding to it is confirmed: call init() '
          'again to find out',
      details: {'draft': pending.draft, 'table': table},
    );
  }

  void _ready() {
    if (!_initialized) throw const SaveslotException('not_initialized', 'call init() first');
  }
}

/// `schema_mismatch`: what the slot lacks or has otherwise, that `init` does not add.
SaveslotException _mismatch(String slot, List<Map<String, Object?>> problems) => SaveslotException(
  'schema_mismatch',
  'the slot $slot lacks tables or fields defineSchema declares that cannot be added (a required '
      'field), or has another source key: only new tables and new optional fields are added to an '
      'existing slot; declare what the slot has, or write to a new slot',
  details: {'tables': problems},
);

/// A draft refused because the slot changed since it was read, or already has what it adds.
bool _changedMeanwhile(SaveslotException e) =>
    e.code == 'draft_outdated' ||
    (e.code == 'invalid_argument' && e.details?['reason'] == 'no_change');

/// A refusal of a draft for its `labels`: a service that does not take the key.
bool _refusesLabels(SaveslotException e) {
  if (e.code != 'invalid_argument') return false;
  // An unknown key, not a label refused for its value: a service that keeps labels and refuses
  // one is told as it is, rather than all of them dropped.
  if (e.details?['reason'] != 'malformed') return false;
  final param = e.details?['param'];
  return param is String && RegExp(r'(^|/)labels$').hasMatch(param);
}

/// A write by source key of one record: the key fields in `external_key`, the rest in `set`, as
/// `update` (no row, no ver). The record has every key field, not null: checked before.
Map<String, Object?> _keyedUpdate(String table, List<String> key, Map<String, Object?> fields) => {
  'intent': 'update',
  'table': table,
  'external_key': {
    for (final e in fields.entries)
      if (key.contains(e.key)) e.key: e.value,
  },
  'set': {
    for (final e in fields.entries)
      if (!key.contains(e.key)) e.key: e.value,
  },
};

/// The outcomes of writes by source key this SDK counts.
const _outcomes = ['created', 'updated', 'unchanged', 'pending', 'skipped'];

/// JavaScript's `Number.MAX_SAFE_INTEGER`: a count above it is not taken, as in connector-ts.
const _maxSafeInteger = 9007199254740991;

/// How a write's ops by source key ended: from `external_key_summary`, or, without it, from each
/// op's `outcome`. A count that is not a whole number is 0, an outcome this SDK does not know is
/// counted in none: a later service that adds an outcome does not make `write` fail.
Map<String, int> _keyedOutcomes(WriteReceipt receipt) {
  final counts = {for (final o in _outcomes) o: 0};
  final summary = receipt.summary;
  if (summary != null) {
    for (final o in _outcomes) {
      final n = summary[o];
      // As JavaScript reads a number: 2.0 is the whole number 2.
      if (n is num && n > 0 && n <= _maxSafeInteger && n == n.truncateToDouble()) {
        counts[o] = n.toInt();
      }
    }
    return counts;
  }
  for (final o in receipt.outcomes) {
    if (o is String && counts.containsKey(o)) counts[o] = counts[o]! + 1;
  }
  return counts;
}

/// How many of a write's revokes by source key took a record away: `external_key_summary.revoked`.
/// Absent, or not a whole number, is 0, as in [_keyedOutcomes].
int _revokedCount(WriteReceipt receipt) {
  final n = receipt.summary?['revoked'];
  // As JavaScript reads a number: 2.0 is the whole number 2.
  if (n is num && n > 0 && n <= _maxSafeInteger && n == n.truncateToDouble()) return n.toInt();
  return 0;
}

/// Whether two lists name the same fields, regardless of order and ASCII case; null is none.
bool _sameFields(List<String>? a, List<String>? b) {
  List<String> norm(List<String>? l) =>
      [for (final f in l ?? const <String>[]) f.toLowerCase()]..sort();
  final x = norm(a), y = norm(b);
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

/// A record's source key, as one text to compare by: its key fields' values in the key's order,
/// text in NFC (the service compares keys as it compares values: text after NFC, code point by
/// code point). `invalid_argument` naming the record when a key field is missing or null.
String _keyOf(Map<String, Object?> fields, List<String> key, String table, int index) {
  final values = [
    for (final field in key)
      switch (fields[field]) {
        null => throw SaveslotException(
          'invalid_argument',
          'record $index (table $table) has no value for $field, a field of the table\'s source '
              'key: every key field needs one',
          details: {'table': table, 'record': index, 'field': field},
        ),
        final String text => unorm.nfc(text),
        final value => value,
      },
  ];
  return jsonEncode(values);
}

/// A value JSON cannot carry: one that is not text, a number, a boolean, null, a list or a map.
class _NotJson implements Exception {
  final String reason;

  const _NotJson(this.reason);
}

/// A record's fields as JSON values, or `invalid_argument` naming the record (its table and
/// index). JSON has no number that is not finite (NaN, an infinity): with [finite], as for a record
/// to write, such a number is refused too; without, as for a revoke's key fields, it is `null`, as
/// connector-ts sends it.
Map<String, Object?> _fieldsJson(
  Map<String, Object?> fields,
  String table,
  int index, {
  bool finite = false,
}) {
  try {
    return _json(fields, finite, Set.identity())! as Map<String, Object?>;
  } on _NotJson catch (e) {
    throw SaveslotException(
      'invalid_argument',
      'record $index (table $table) has a value JSON cannot carry (${e.reason})',
      details: {'table': table, 'record': index},
      cause: e,
    );
  }
}

Object? _json(Object? value, bool finite, Set<Object> open) {
  switch (value) {
    case null || String() || bool():
      return value;
    // `num`, not `int` and `double`: on the web an infinity is an `int` too.
    case num():
      if (value.isFinite) return value;
      if (finite) throw _NotJson('$value is not a JSON number');
      return null;
    case Map<Object?, Object?>():
    case Iterable<Object?>():
      if (!open.add(value)) throw const _NotJson('a value contains itself');
      try {
        if (value is Map<Object?, Object?>) {
          final out = <String, Object?>{};
          for (final MapEntry(:key, :value) in value.entries) {
            if (key is! String) throw const _NotJson('a map key is not text');
            out[key] = _json(value, finite, open);
          }
          return out;
        }
        return [for (final v in value as Iterable<Object?>) _json(v, finite, open)];
      } finally {
        open.remove(value);
      }
    default:
      throw _NotJson('a ${value.runtimeType} is not a JSON value');
  }
}

/// The ops a refusal from the service names, by their index in the write (`ops/<i>` in `param`
/// or in a detail's `path`, a detail's `op`, the `ops` of `duplicate_external_key`).
List<int> _namedOps(Map<String, Object?>? error) {
  if (error == null) return const [];
  final found = <int>[];
  final path = RegExp(r'^ops/(\d+)(?:/|$)');
  void fromPath(Object? p) {
    final m = p is String ? path.firstMatch(p) : null;
    final i = m == null ? null : int.tryParse(m.group(1)!);
    if (i != null) found.add(i);
  }

  void fromIndex(Object? i) {
    // As JavaScript's Number.isSafeInteger: 2.0 is the whole number 2.
    if (i is num && i.isFinite && i == i.truncateToDouble() && i.abs() <= _maxSafeInteger) {
      found.add(i.toInt());
    }
  }

  fromPath(error['param']);
  if (error['ops'] case final List<Object?> ops) ops.forEach(fromIndex);
  if (error['details'] case final List<Object?> details) {
    for (final d in details) {
      if (d is! Map<String, Object?>) continue;
      fromIndex(d['op']);
      fromPath(d['path']);
    }
  }
  return found;
}

/// An error from part [n] of a write, with what the call had applied before it, and the records
/// (by their index in the call, from [indexes]) whose ops the refusal names. A part the service
/// refused because its key was used with other records is `key_reused`.
SaveslotException _partError(
  SaveslotException e,
  WriteResult written,
  int n,
  int total,
  List<int> indexes,
) {
  final records = {
    for (final i in _namedOps(e.details))
      if (i < indexes.length) indexes[i],
  }.toList()..sort();
  if (e.code == 'invalid_argument' && e.details?['reason'] == 'idempotency_key_reuse') {
    return SaveslotException(
      'key_reused',
      'this key was used before with other records: write ${n + 1} of $total was refused, '
          'the $n before it are applied; retry with the records first sent under this key, in '
          'the same order, or write the rest under a new key',
      status: e.status,
      details: e.details,
      written: written,
      records: records.isEmpty ? null : records,
      cause: e,
    );
  }
  final which = records.isEmpty
      ? ''
      : ' (write ${n + 1} of $total; record${records.length == 1 ? '' : 's'} '
            '${records.join(', ')})';
  return SaveslotException(
    e.code,
    '${e.message}$which',
    status: e.status,
    details: e.details,
    written: written,
    records: records.isEmpty ? null : records,
    cause: e.cause ?? e,
  );
}

/// Sets up a [ConnectorClient]. Each setter returns the builder, so calls can be chained.
class ConnectorClientBuilder {
  ConnectorManifest? _manifest;
  String? _credential;
  String? _baseUrl;
  ConnectorProvider? _provider;
  Map<String, String> _headers = {};
  http.Client? _httpClient;
  Duration? _timeout;
  int? _retries;
  Sleep? _sleep;

  ConnectorClientBuilder._();

  /// The connector's description of itself. Required.
  ConnectorClientBuilder setManifest(ConnectorManifest manifest) => this.._manifest = manifest;

  /// The connection credential for this connector. Required. Give it `saveslot.schema` when
  /// `init` has a slot to create.
  ConnectorClientBuilder setCredential(String credential) => this.._credential = credential;

  /// The service's base URL. Required.
  ConnectorClientBuilder setBaseUrl(String baseUrl) => this.._baseUrl = baseUrl;

  /// The developer's implementation: the slot and tables the connector writes to. Required.
  ConnectorClientBuilder setProvider(ConnectorProvider provider) => this.._provider = provider;

  /// Extra headers on every request. They cannot name the SDK's own: `Authorization`,
  /// `Content-Type`, `Accept`, `User-Agent`, `X-Task-Id`, `Idempotency-Key`, `Prefer`.
  ConnectorClientBuilder setHeaders(Map<String, String> headers) =>
      this.._headers = Map.of(headers);

  /// The HTTP client to call the service with (package:http); defaults to one the SDK makes.
  ConnectorClientBuilder setHttpClient(http.Client client) => this.._httpClient = client;

  /// How long one request may take: above zero (default 30 s).
  ConnectorClientBuilder setTimeout(Duration timeout) => this.._timeout = timeout;

  /// Tries after no answer, 429 or 503: from 0 to [maxRetries] (default 4).
  ConnectorClientBuilder setRetries(int retries) => this.._retries = retries;

  /// Waits between tries; tests replace it.
  ConnectorClientBuilder setSleep(Sleep sleep) => this.._sleep = sleep;

  /// Checks the settings and makes the SDK. Throws `invalid_config`, naming what is wrong.
  ConnectorClient build() {
    final manifest = _checkManifest(_manifest);
    final credential = _credential;
    if (credential == null || credential.isEmpty) {
      throw _invalid('credential', 'the credential is not set');
    }
    if (!_token.hasMatch(credential)) {
      // The message does not quote it: the credential is in no error.
      throw _invalid(
        'credential',
        'the credential has characters a token cannot have (white space, a line break, …)',
      );
    }
    final baseUrl = _baseUrl;
    if (baseUrl == null || baseUrl.isEmpty) throw _invalid('baseUrl', 'the base URL is not set');
    final provider = _provider;
    if (provider == null) throw _invalid('provider', 'the provider is not set');
    final timeout = _timeout;
    if (timeout != null && timeout <= Duration.zero) {
      throw _invalid('timeout', 'the timeout must be above zero');
    }
    final retries = _retries;
    if (retries != null && (retries < 0 || retries > maxRetries)) {
      throw _invalid('retries', 'retries must be a whole number from 0 to $maxRetries');
    }
    final headers = <String, String>{};
    for (final MapEntry(:key, :value) in _headers.entries) {
      if (reservedHeaders.contains(key.toLowerCase())) {
        throw _invalid('headers.$key', 'the SDK sets $key itself');
      }
      headers[key.toLowerCase()] = value;
    }
    final client = SaveslotClient(
      baseUrl: baseUrl,
      credential: credential,
      httpClient: _httpClient,
      timeout: timeout ?? const Duration(seconds: 30),
      retries: retries ?? 4,
      sleep: _sleep,
      userAgent: 'saveslot-connector-flutter/$sdkVersion (${manifest.id}/${manifest.version})',
      headers: headers,
    );
    return ConnectorClient._create(manifest, provider, client);
  }
}

/// A copy of the manifest, once its required fields are there and its platforms are valid.
ConnectorManifest _checkManifest(ConnectorManifest? m) {
  if (m == null) throw _invalid('manifest', 'the manifest is not set');
  for (final (field, value) in [
    ('id', m.id),
    ('name', m.name),
    ('description', m.description),
    ('logo', m.logo),
    ('version', m.version),
    ('publisher', m.publisher),
  ]) {
    if (value.trim().isEmpty) throw _invalid('manifest.$field', 'the manifest has no $field');
  }
  if (m.platforms.isEmpty) {
    throw _invalid('manifest.platforms', 'the manifest needs at least one platform');
  }
  final seen = <ConnectorPlatform>{};
  for (final p in m.platforms) {
    if (!seen.add(p)) {
      throw _invalid('manifest.platforms', 'the platform ${p.value} is listed twice');
    }
  }
  final given = m.packages ?? const {};
  for (final p in seen) {
    if (p == ConnectorPlatform.cloud) continue;
    final value = given[p];
    if (value == null || value.trim().isEmpty) {
      throw _invalid(
        'manifest.packages.${p.value}',
        'the platform ${p.value} needs its package address',
      );
    }
  }
  for (final p in given.keys) {
    if (!seen.contains(p) || p == ConnectorPlatform.cloud) {
      throw _invalid(
        'manifest.packages.${p.value}',
        'a package address for ${p.value}, which is not listed',
      );
    }
  }
  return m.copyWith(
    platforms: List.unmodifiable(seen),
    packages: m.packages == null ? null : Map.unmodifiable(m.packages!),
  );
}

SaveslotException _invalid(String field, String message) =>
    SaveslotException('invalid_config', message, details: {'field': field});
