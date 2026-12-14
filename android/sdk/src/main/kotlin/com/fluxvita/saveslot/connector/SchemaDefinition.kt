package com.fluxvita.saveslot.connector

// Slot and table definitions, as a connector declares them. Only what the service accepts today is
// here. Aliases come later. Of the changes to an existing slot, the SDK makes only those a slot that
// grows needs: new tables and new optional fields (`init`).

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
    /** What the field is called in people's languages, by BCP 47 language tag; see [TableDefinition.labels]. */
    val labels: Map<String, String>? = null,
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
    /**
     * What the table is called in people's languages, by BCP 47 language tag (`en`, `zh-CN`):
     * `mapOf("en" to "Messages", "zh-CN" to "邮件")`. A host shows them when someone reads a source's
     * records or picks what to take from a source. They go to connector-core with the schema draft;
     * a slot's own schema has no labels, so the service itself does not keep them.
     */
    val labels: Map<String, String>? = null,
)

/**
 * Fields many sources share, ready to put in a table, each with its names in people's languages, so
 * connector authors do not translate them again. Use one as it is, or with changes:
 * `CommonFields.startAt.copy(required = true)`.
 */
object CommonFields {
    /** When the record started: a sleep, a workout, a reading's moment. */
    val startAt =
        FieldDefinition(
            name = "start_at",
            type = FieldType.ZONED_DATETIME,
            description = "When it started",
            labels = mapOf("en" to "Start", "zh-CN" to "开始时间", "zh-TW" to "開始時間"),
        )

    /** When the record ended. */
    val endAt =
        FieldDefinition(
            name = "end_at",
            type = FieldType.ZONED_DATETIME,
            description = "When it ended",
            labels = mapOf("en" to "End", "zh-CN" to "结束时间", "zh-TW" to "結束時間"),
        )

    /** The app that wrote the record into the source, e.g. a phone's health store. */
    val sourceApp =
        FieldDefinition(
            name = "source_app",
            type = FieldType.TEXT,
            description = "The app that wrote it",
            labels = mapOf("en" to "App", "zh-CN" to "来源应用", "zh-TW" to "來源應用程式"),
        )

    /** The device the record was measured or made on. */
    val device =
        FieldDefinition(
            name = "device",
            type = FieldType.TEXT,
            description = "The device it came from",
            labels = mapOf("en" to "Device", "zh-CN" to "设备", "zh-TW" to "裝置"),
        )
}
