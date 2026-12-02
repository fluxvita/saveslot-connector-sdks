// Slot and table definitions, as a connector declares them, and the builder the SDK hands to the
// developer's provider. Only what the service accepts today is here: aliases, and changing an
// existing slot, come with later versions of the service, which answers `not_in_this_version` to
// each, so this version of the SDK does not offer them.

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

class FieldDefinition {
  /// Letters, digits and underscores, starting with a letter, at most 63 characters.
  final String name;
  final FieldType type;

  /// What the field holds. Required.
  final String description;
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
    this.required,
    this.unit,
    this.values,
    this.min,
    this.max,
    this.ref,
  });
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

/// The schema document of a draft that creates a slot with its tables.
Map<String, Object?> newSlotDocument(DeclaredSchema schema) => {
  'slot': schema.slot,
  'base_version': null,
  'timezone': schema.timezone,
  'tables': [for (final t in schema.tables) _tableDocument(t)],
};

Map<String, Object?> _tableDocument(TableDefinition t) => {
  'name': t.name,
  'kind': 'base',
  'description': t.description,
  'time': switch (t.time) {
    TableTimeEvent(:final field) => {'type': 'event', 'field': field},
    TableTimeState(:final granularity) => {'type': 'state', 'granularity': granularity.value},
    TableTimeNone() => {'type': 'none'},
  },
  'fields': [for (final f in t.fields) _fieldDocument(f)],
  if (t.entityKey != null) 'entity_key': t.entityKey,
  if (t.duplicateKeys != null) 'duplicate_keys': t.duplicateKeys,
  if (t.together != null) 'together': t.together,
  if (t.externalKey != null) 'external_key': t.externalKey,
};

Map<String, Object?> _fieldDocument(FieldDefinition f) => {
  'name': f.name,
  'type': f.type.value,
  'description': f.description,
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
