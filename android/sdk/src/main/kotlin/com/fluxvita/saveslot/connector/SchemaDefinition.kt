package com.fluxvita.saveslot.connector

// Slot and table definitions, as a connector declares them. Only what the service accepts today is
// here: aliases, and changing an existing slot, come with later versions of the service, which
// answers `not_in_this_version` to each, so this version of the SDK does not offer them.

/** Field types. */
enum class FieldType(
    /** The type's name in a schema document. */
    val value: String,
) {
    TEXT("text"),
    INTEGER("integer"),
    DECIMAL("decimal"),
    BOOLEAN("boolean"),
    ENUM("enum"),
    DATE("date"),
    ZONED_DATETIME("zoned_datetime"),
    QUANTITY("quantity"),
    REF("ref"),
}

/** What a `ref` field points at. */
enum class RefTarget(
    val value: String,
) {
    ROW("row"),
    ENTITY("entity"),
}

/** A `ref` field's target: a table in the same slot. */
data class FieldRef(
    val table: String,
    val target: RefTarget,
)

data class FieldDefinition(
    /** Letters, digits and underscores, starting with a letter, at most 63 characters. */
    val name: String,
    val type: FieldType,
    /** What the field holds. Required. */
    val description: String,
    val required: Boolean? = null,
    /** `quantity`: the unit, from the unit vocabulary (`km`, `min`, `CNY`, …). */
    val unit: String? = null,
    /** `enum`: the values. */
    val values: List<String>? = null,
    /** The lowest value: a number, or text (a date, say). */
    val min: Any? = null,
    /** The highest value: a number, or text. */
    val max: Any? = null,
    /** `ref`: the table pointed at, in the same slot. */
    val ref: FieldRef? = null,
)

/** The granularity of a state table's values. */
enum class StateGranularity(
    val value: String,
) {
    DATE("date"),
    INSTANT("instant"),
}

/** How a table relates to time. */
sealed class TableTime {
    /** Each row is one thing that happened at [field] (a required `date` or `zoned_datetime`). */
    data class Event(
        val field: String,
    ) : TableTime()

    /** Each entity has values that change over time. */
    data class State(
        val granularity: StateGranularity,
    ) : TableTime()

    /** Rows with no time. */
    data object None : TableTime()
}

data class TableDefinition(
    /** Letters, digits and underscores, starting with a letter, at most 63 characters. */
    val name: String,
    /** What one row is. Required. */
    val description: String,
    val time: TableTime,
    val fields: List<FieldDefinition>,
    /** State tables: the natural key of an entity (required fields). */
    val entityKey: List<String>? = null,
    /** Event and timeless tables: sets of fields that mark a suspected duplicate. */
    val duplicateKeys: List<List<String>>? = null,
    /** Fields that conflict as one unit. */
    val together: List<List<String>>? = null,
    /**
     * Event and timeless tables: the fields that identify a record in the system it comes from
     * (1–4 `text`, `enum` or `integer` fields, none in [together]), e.g. `listOf("origin",
     * "external_id")`. Records of such a table are written by this key: the first time a key is
     * written it adds a row, after that it updates that row.
     */
    val externalKey: List<String>? = null,
)
