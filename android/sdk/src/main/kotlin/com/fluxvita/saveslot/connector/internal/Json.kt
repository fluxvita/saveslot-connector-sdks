package com.fluxvita.saveslot.connector.internal

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import java.util.IdentityHashMap

/** A value JSON cannot carry: one that is not text, a number, a boolean, null, a list or a map. */
internal class NotJsonException(
    message: String,
) : Exception(message)

/**
 * A Kotlin value as JSON: text, numbers, booleans, null, lists and arrays of values, maps of text to
 * values. A number that is not finite is `null`, as JSON has no such number. Anything else, or a
 * list or map that contains itself, is a [NotJsonException].
 */
internal fun toJson(value: Any?): JsonElement = toJson(value, IdentityHashMap())

private fun toJson(
    value: Any?,
    open: IdentityHashMap<Any, Unit>,
): JsonElement =
    when (value) {
        null -> JsonNull
        is String -> JsonPrimitive(value)
        is Boolean -> JsonPrimitive(value)
        is Int, is Long, is Short, is Byte -> JsonPrimitive(value as Number)
        is Double -> if (value.isFinite()) JsonPrimitive(value) else JsonNull
        is Float -> if (value.isFinite()) JsonPrimitive(value) else JsonNull
        is JsonElement -> value
        is Map<*, *> ->
            nested(value, open) {
                JsonObject(
                    value.entries.associate { (k, v) ->
                        if (k !is String) throw NotJsonException("a map key is not text")
                        k to toJson(v, open)
                    },
                )
            }
        is Iterable<*> -> nested(value, open) { JsonArray(value.map { toJson(it, open) }) }
        is Array<*> -> nested(value, open) { JsonArray(value.map { toJson(it, open) }) }
        else -> throw NotJsonException("a ${value::class.java.simpleName} is not a JSON value")
    }

private fun nested(
    value: Any,
    open: IdentityHashMap<Any, Unit>,
    make: () -> JsonElement,
): JsonElement {
    if (open.containsKey(value)) throw NotJsonException("a value contains itself")
    open[value] = Unit
    try {
        return make()
    } finally {
        open.remove(value)
    }
}

/** JSON as plain Kotlin values: maps, lists, text, `Long` or `Double`, booleans and null. */
internal fun fromJson(element: JsonElement): Any? =
    when (element) {
        is JsonNull -> null
        is JsonObject -> element.mapValues { fromJson(it.value) }
        is JsonArray -> element.map { fromJson(it) }
        is JsonPrimitive ->
            when {
                element.isString -> element.content
                else -> element.booleanOrNull ?: element.longOrNull ?: element.doubleOrNull
            }
    }

internal fun JsonElement?.asObject(): JsonObject? = this as? JsonObject

internal fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

internal fun JsonObject.number(key: String): Double? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
