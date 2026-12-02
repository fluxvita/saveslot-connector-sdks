package com.fluxvita.saveslot.connector

/** Implemented by the connector developer and set on the SDK's builder. */
interface ConnectorProvider {
    /** Add the slot and its tables to [schema], and return it. Called once, by `init`. */
    fun defineSchema(schema: SchemaBuilder): SchemaBuilder
}

/** What `defineSchema` declared. */
internal data class DeclaredSchema(
    val slot: String,
    val timezone: String,
    val tables: List<TableDefinition>,
)

/** Collects the slot and the tables a connector writes to. */
class SchemaBuilder internal constructor() {
    private var slot: Pair<String, String>? = null
    private val tables = mutableListOf<TableDefinition>()

    /** The slot written to, and its IANA time zone (`UTC`, `Asia/Shanghai`). Exactly once. */
    fun addSlot(
        slot: String,
        timezone: String,
    ): SchemaBuilder {
        if (this.slot != null) {
            throw invalidSchema("a connector writes to one slot: addSlot was called twice")
        }
        if (slot.isBlank() || timezone.isBlank()) {
            throw invalidSchema("addSlot needs a slot name and a time zone")
        }
        this.slot = slot to timezone
        return this
    }

    /** A table in the slot. Table names are unique regardless of ASCII case. */
    fun addTable(table: TableDefinition): SchemaBuilder {
        val name = table.name.lowercase()
        if (tables.any { it.name.lowercase() == name }) {
            throw invalidSchema("the table ${table.name} was added twice")
        }
        tables.add(table)
        return this
    }

    /** What was declared; the SDK calls it after `defineSchema`. */
    internal fun declared(): DeclaredSchema {
        val (name, timezone) = slot ?: throw invalidSchema("defineSchema did not call addSlot")
        if (tables.isEmpty()) throw invalidSchema("defineSchema did not add any table")
        return DeclaredSchema(name, timezone, tables.toList())
    }
}

private fun invalidSchema(message: String) = SaveslotException("invalid_schema", message)
