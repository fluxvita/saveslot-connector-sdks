// Slot and table definitions, as a connector declares them, and the builder the SDK hands to the
// developer's provider. Only what the service accepts today is here. Aliases come later, and the
// service answers `not_in_this_version` to them. Of the changes to an existing slot, the SDK makes
// only those a slot that grows needs: new tables and new optional fields (`init`).

import 'errors.dart';

/// Field types.
enum FieldType {
  text('text'),
  integer('integer'),
  decimal('decimal'),
  boolean('boolean'),
  enumeration('enum'),
  date('date'),
  zonedDatetime('zoned_datetime'),
  quantity('quantity'),
  ref('ref');

  /// The type's name in a schema document.
  final String value;

  const FieldType(this.value);
}

/// What a `ref` field points at.
enum RefTarget {
  row('row'),
  entity('entity');

  final String value;

  const RefTarget(this.value);
}

/// A `ref` field's target: a table in the same slot.
class FieldRef {
  final String table;
  final RefTarget target;

  const FieldRef(this.table, this.target);
}

/// What a table or a field is called in people's languages, by BCP 47 language tag (`en`,
/// `zh-CN`): `{'en': 'Weight', 'zh-CN': '体重'}`. A host shows them when someone reads a source's
/// records or picks what to take from a source. They go to connector-core with the schema draft; a
/// slot's own schema has no labels, so the service itself does not keep them.
typedef Labels = Map<String, String>;

class FieldDefinition {
  /// Letters, digits and underscores, starting with a letter, at most 63 characters.
  final String name;
  final FieldType type;

  /// What the field holds. Required.
  final String description;

  /// What the field is called in people's languages.
  final Labels? labels;
  final bool? required;

  /// `quantity`: the unit, from the unit vocabulary (`km`, `min`, `CNY`, …).
  final String? unit;

  /// `enum`: the values.
  final List<String>? values;

  /// The lowest value: a number, or text (a date, say).
  final Object? min;

  /// The highest value: a number, or text.
  final Object? max;

  /// `ref`: the table pointed at, in the same slot.
  final FieldRef? ref;

  const FieldDefinition(
    this.name,
    this.type,
    this.description, {
    this.labels,
    this.required,
    this.unit,
    this.values,
    this.min,
    this.max,
    this.ref,
  });

  /// A copy with the values given changed: how a field of [CommonFields] is used changed
  /// (`CommonFields.startAt.copyWith(required: true)`), as connector-ts spreads one.
  FieldDefinition copyWith({
    String? name,
    FieldType? type,
    String? description,
    Labels? labels,
    bool? required,
    String? unit,
    List<String>? values,
    Object? min,
    Object? max,
    FieldRef? ref,
  }) => FieldDefinition(
    name ?? this.name,
    type ?? this.type,
    description ?? this.description,
    labels: labels ?? this.labels,
    required: required ?? this.required,
    unit: unit ?? this.unit,
    values: values ?? this.values,
    min: min ?? this.min,
    max: max ?? this.max,
    ref: ref ?? this.ref,
  );
}

/// Fields many sources share, ready to put in a table, each with its names in people's languages,
/// so connector authors do not translate them again. Use one as it is, or changed:
/// `CommonFields.startAt.copyWith(required: true)`.
abstract final class CommonFields {
  /// When the record started: a sleep, a workout, a reading's moment.
  static const FieldDefinition startAt = FieldDefinition(
    'start_at',
    FieldType.zonedDatetime,
    'When it started',
    labels: {'en': 'Start', 'zh-CN': '开始时间', 'zh-TW': '開始時間'},
  );

  /// When the record ended.
  static const FieldDefinition endAt = FieldDefinition(
    'end_at',
    FieldType.zonedDatetime,
    'When it ended',
    labels: {'en': 'End', 'zh-CN': '结束时间', 'zh-TW': '結束時間'},
  );

  /// The app that wrote the record into the source, e.g. a phone's health store.
  static const FieldDefinition sourceApp = FieldDefinition(
    'source_app',
    FieldType.text,
    'The app that wrote it',
    labels: {'en': 'App', 'zh-CN': '来源应用', 'zh-TW': '來源應用程式'},
  );

  /// The device the record was measured or made on.
  static const FieldDefinition device = FieldDefinition(
    'device',
    FieldType.text,
    'The device it came from',
    labels: {'en': 'Device', 'zh-CN': '设备', 'zh-TW': '裝置'},
  );
}

/// The granularity of a state table's values.
enum StateGranularity {
  date('date'),
  instant('instant');

  final String value;

  const StateGranularity(this.value);
}

/// How a table relates to time.
sealed class TableTime {
  const TableTime();

  /// Each row is one thing that happened at [field] (a required `date` or `zoned_datetime`).
  const factory TableTime.event(String field) = TableTimeEvent;

  /// Each entity has values that change over time.
  const factory TableTime.state(StateGranularity granularity) = TableTimeState;

  /// Rows with no time.
  static const TableTime none = TableTimeNone();
}

class TableTimeEvent extends TableTime {
  final String field;

  const TableTimeEvent(this.field);
}

class TableTimeState extends TableTime {
  final StateGranularity granularity;

  const TableTimeState(this.granularity);
}

class TableTimeNone extends TableTime {
  const TableTimeNone();
}

class TableDefinition {
  /// Letters, digits and underscores, starting with a letter, at most 63 characters.
  final String name;

  /// What one row is. Required.
  final String description;

  /// What the table is called in people's languages.
  final Labels? labels;
  final TableTime time;
  final List<FieldDefinition> fields;

  /// State tables: the natural key of an entity (required fields).
  final List<String>? entityKey;

  /// Event and timeless tables: sets of fields that mark a suspected duplicate.
  final List<List<String>>? duplicateKeys;

  /// Fields that conflict as one unit.
  final List<List<String>>? together;

  /// Event and timeless tables: the fields that identify a record in the system it comes from
  /// (1–4 `text`, `enum` or `integer` fields, none in [together]), e.g. `['origin',
  /// 'external_id']`. Records of such a table are written by this key: the first time a key is
  /// written it adds a row, after that it updates that row.
  final List<String>? externalKey;

  const TableDefinition({
    required this.name,
    required this.description,
    this.labels,
    required this.time,
    required this.fields,
    this.entityKey,
    this.duplicateKeys,
    this.together,
    this.externalKey,
  });

  /// A copy with another name.
  TableDefinition renamed(String name) => TableDefinition(
    name: name,
    description: description,
    labels: labels,
    time: time,
    fields: fields,
    entityKey: entityKey,
    duplicateKeys: duplicateKeys,
    together: together,
    externalKey: externalKey,
  );
}

/// Implemented by the connector developer and set on the SDK's builder.
abstract interface class ConnectorProvider {
  /// Add the slot and its tables to [schema], and return it. Called once, by `init`.
  SchemaBuilder defineSchema(SchemaBuilder schema);
}

/// What `defineSchema` declared.
class DeclaredSchema {
  final String slot;
  final String timezone;
  final List<TableDefinition> tables;

  const DeclaredSchema(this.slot, this.timezone, this.tables);
}

/// Collects the slot and the tables a connector writes to.
class SchemaBuilder {
  String? _slot;
  String? _timezone;
  final List<TableDefinition> _tables = [];

  SchemaBuilder();

  /// The slot written to, and its IANA time zone (`UTC`, `Asia/Shanghai`). Exactly once.
  SchemaBuilder addSlot(String slot, String timezone) {
    if (_slot != null) {
      throw _invalidSchema('a connector writes to one slot: addSlot was called twice');
    }
    if (slot.trim().isEmpty || timezone.trim().isEmpty) {
      throw _invalidSchema('addSlot needs a slot name and a time zone');
    }
    _slot = slot;
    _timezone = timezone;
    return this;
  }

  /// A table in the slot. Table names are unique regardless of ASCII case.
  SchemaBuilder addTable(TableDefinition table) {
    final name = table.name.toLowerCase();
    if (_tables.any((t) => t.name.toLowerCase() == name)) {
      throw _invalidSchema('the table ${table.name} was added twice');
    }
    _checkLabels(table.labels, 'the table ${table.name}');
    for (final f in table.fields) {
      _checkLabels(f.labels, 'the field ${table.name}.${f.name}');
    }
    _tables.add(table);
    return this;
  }

  /// What was declared; the SDK calls it after `defineSchema`.
  DeclaredSchema declared() {
    final slot = _slot;
    final timezone = _timezone;
    if (slot == null || timezone == null) {
      throw _invalidSchema('defineSchema did not call addSlot');
    }
    if (_tables.isEmpty) throw _invalidSchema('defineSchema did not add any table');
    return DeclaredSchema(slot, timezone, List.unmodifiable(_tables));
  }
}

SaveslotException _invalidSchema(String message) => SaveslotException('invalid_schema', message);

/// A BCP 47 language tag, as far as the form goes: `en`, `zh-CN`, `zh-Hant-TW`.
final RegExp _languageTag = RegExp(r'^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$');

/// The most characters a label has (UTF-16 code units, as JavaScript counts them).
const int _maxLabel = 200;

void _checkLabels(Labels? labels, String of) {
  if (labels == null) return;
  for (final MapEntry(key: tag, value: label) in labels.entries) {
    if (!_languageTag.hasMatch(tag)) {
      throw _invalidSchema('the labels of $of: $tag is not a language tag (en, zh-CN)');
    }
    if (label.trim().isEmpty || label.length > _maxLabel) {
      throw _invalidSchema('the labels of $of: the $tag label must be 1–$_maxLabel characters');
    }
  }
}

/// The schema document of a draft that creates a slot with its tables.
Map<String, Object?> newSlotDocument(DeclaredSchema schema) => {
  'slot': schema.slot,
  'base_version': null,
  'timezone': schema.timezone,
  'tables': [for (final t in schema.tables) tableDocument(t)],
};

/// The same document without any `labels`: for a service that keeps none.
Map<String, Object?> withoutLabels(Map<String, Object?> document) {
  final tables = document['tables'];
  return {
    ...document,
    'tables': [
      if (tables is List<Object?>)
        for (final t in tables)
          if (t is Map<String, Object?>)
            {
              for (final e in t.entries)
                if (e.key != 'labels') e.key: e.value,
              'fields': [
                if (t['fields'] case final List<Object?> fields)
                  for (final f in fields)
                    f is Map<String, Object?>
                        ? {
                            for (final e in f.entries)
                              if (e.key != 'labels') e.key: e.value,
                          }
                        : f,
              ],
            }
          else
            t,
    ],
  };
}

/// A table as a schema document has it.
Map<String, Object?> tableDocument(TableDefinition t) => {
  'name': t.name,
  'kind': 'base',
  'description': t.description,
  if (t.labels != null) 'labels': t.labels,
  'time': switch (t.time) {
    TableTimeEvent(:final field) => {'type': 'event', 'field': field},
    TableTimeState(:final granularity) => {'type': 'state', 'granularity': granularity.value},
    TableTimeNone() => {'type': 'none'},
  },
  'fields': [for (final f in t.fields) fieldDocument(f)],
  if (t.entityKey != null) 'entity_key': t.entityKey,
  if (t.duplicateKeys != null) 'duplicate_keys': t.duplicateKeys,
  if (t.together != null) 'together': t.together,
  if (t.externalKey != null) 'external_key': t.externalKey,
};

/// A field as a schema document has it.
Map<String, Object?> fieldDocument(FieldDefinition f) => {
  'name': f.name,
  'type': f.type.value,
  'description': f.description,
  if (f.labels != null) 'labels': f.labels,
  if (f.required != null) 'required': f.required,
  if (f.unit != null) 'unit': f.unit,
  if (f.values != null) 'values': f.values,
  if (f.min != null) 'min': _bound(f, 'min', f.min),
  if (f.max != null) 'max': _bound(f, 'max', f.max),
  if (f.ref != null) 'ref': {'table': f.ref!.table, 'target': f.ref!.target.value},
};

/// A field's `min` or `max`: a number or text.
Object _bound(FieldDefinition f, String which, Object? value) {
  if (value is num && value.isFinite || value is String) return value!;
  throw SaveslotException(
    'invalid_schema',
    'the $which of the field ${f.name} is not a number or text',
  );
}
