package com.fluxvita.saveslot.connector.internal

import com.fluxvita.saveslot.connector.DeclaredSchema
import com.fluxvita.saveslot.connector.FieldDefinition
import com.fluxvita.saveslot.connector.SaveslotException
import com.fluxvita.saveslot.connector.TableDefinition
import com.fluxvita.saveslot.connector.TableTime
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** The schema document of a draft that creates a slot with its tables. */
internal fun newSlotDocument(schema: DeclaredSchema): JsonObject =
    buildJsonObject {
        put("slot", schema.slot)
        put("base_version", JsonNull)
        put("timezone", schema.timezone)
        put("tables", buildJsonArray { schema.tables.forEach { add(tableDocument(it)) } })
    }

/** The same document without any `labels`: for a service that keeps none. */
internal fun withoutLabels(document: JsonObject): JsonObject {
    val tables = document["tables"] as? JsonArray ?: JsonArray(emptyList())
    return JsonObject(document + ("tables" to JsonArray(tables.map(::tableWithoutLabels))))
}

private fun tableWithoutLabels(t: JsonElement): JsonElement {
    if (t !is JsonObject) return t
    val fields = t["fields"] as? JsonArray ?: JsonArray(emptyList())
    return JsonObject(t.filterKeys { it != "labels" } + ("fields" to JsonArray(fields.map(::dropLabels))))
}

private fun dropLabels(e: JsonElement): JsonElement = if (e is JsonObject) JsonObject(e.filterKeys { it != "labels" }) else e

/** A table as a schema document has it. */
internal fun tableDocument(t: TableDefinition): JsonObject =
    buildJsonObject {
        put("name", t.name)
        put("kind", "base")
        put("description", t.description)
        t.labels?.let { put("labels", labelsDocument(it)) }
        put("time", timeDocument(t.time))
        put("fields", buildJsonArray { t.fields.forEach { add(fieldDocument(it)) } })
        t.entityKey?.let { put("entity_key", toJson(it)) }
        t.duplicateKeys?.let { put("duplicate_keys", toJson(it)) }
        t.together?.let { put("together", toJson(it)) }
        t.externalKey?.let { put("external_key", toJson(it)) }
    }

private fun timeDocument(time: TableTime): JsonObject =
    when (time) {
        is TableTime.Event ->
            buildJsonObject {
                put("type", "event")
                put("field", time.field)
            }
        is TableTime.State ->
            buildJsonObject {
                put("type", "state")
                put("granularity", time.granularity.value)
            }
        TableTime.None -> buildJsonObject { put("type", "none") }
    }

/** A field as a schema document has it. */
internal fun fieldDocument(f: FieldDefinition): JsonObject =
    buildJsonObject {
        put("name", f.name)
        put("type", f.type.value)
        put("description", f.description)
        f.labels?.let { put("labels", labelsDocument(it)) }
        f.required?.let { put("required", it) }
        f.unit?.let { put("unit", it) }
        f.values?.let { put("values", toJson(it)) }
        f.min?.let { put("min", bound(f, "min", it)) }
        f.max?.let { put("max", bound(f, "max", it)) }
        f.ref?.let {
            put(
                "ref",
                buildJsonObject {
                    put("table", it.table)
                    put("target", it.target.value)
                },
            )
        }
    }

private fun labelsDocument(labels: Map<String, String>): JsonObject = JsonObject(labels.mapValues { JsonPrimitive(it.value) })

/** A field's `min` or `max`: a number or text. */
private fun bound(
    f: FieldDefinition,
    which: String,
    value: Any,
): JsonElement {
    val json =
        try {
            if (value is Number || value is String) toJson(value) else null
        } catch (_: NotJsonException) {
            null
        }
    if (json !is JsonPrimitive || json is JsonNull) {
        throw SaveslotException("invalid_schema", "the $which of the field ${f.name} is not a number or text")
    }
    return json
}
