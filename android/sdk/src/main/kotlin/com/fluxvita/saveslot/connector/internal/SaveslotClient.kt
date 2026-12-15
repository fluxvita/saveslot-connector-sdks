package com.fluxvita.saveslot.connector.internal

// `SaveslotClient`: the SDK's internal class that calls the service over HTTP. Its state is
// private; the public `ConnectorClient` holds one and is the only way in.
//
// The credential is sent in `Authorization` and nowhere else, and is in no error message.
// A call with no answer, or answered with 429 / 503, is tried again after a wait; a write carries
// an idempotency key, so trying it again is safe.
//
// Header values go out as UTF-8 bytes: a task like "整理账单" is encoded, not refused, and a value
// that cannot be sent is an `invalid_argument` before anything is sent, not a request tried again
// as if the service had not answered. So is a body that cannot be serialized: it is serialized
// once, before the first try.

import com.fluxvita.saveslot.connector.SaveslotException
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.IOException
import java.net.URLEncoder
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** One slot as the catalog lists it. */
internal data class SlotSummary(
    val slot: String,
    val slotId: String,
    /** The slot's schema version. */
    val sv: Long,
    val timezone: String,
    /** Every table of the slot, over all pages of the catalog: name and kind. */
    val tables: List<Pair<String, String>>,
)

/** One table as the catalog describes it. */
internal data class TableInfo(
    val slot: String,
    val table: String,
    /** The slot's schema version, sent back with writes. */
    val sv: Long,
    /** `base` or `derived`; empty when the answer has none. */
    val kind: String,
    val fields: List<String>,
    /** The table's source key (`external_key`): its field names; null when it has none. */
    val externalKey: List<String>? = null,
)

internal data class WriteOptions(
    /** Makes sending the same write again safe: it is applied once within 24 hours. */
    val idempotencyKey: String? = null,
    /** What the write is part of, shown in the slot's history (`X-Task-Id`). */
    val task: String? = null,
)

/** The parts of a write receipt the SDK reads. */
internal data class WriteReceipt(
    /**
     * `saved`: in effect. `pending`: some of it waits for the user. [SaveslotClient.write] refuses
     * any other value, or none, as connector-ts does.
     */
    val status: String,
    /** The items the write opened for the user; absent or not a list is none. */
    val pending: Int,
    /** The service had already applied a write with this idempotency key: this is its receipt. */
    val replayed: Boolean,
    /**
     * Writes by source key: how many of its ops ended each way (`external_key_summary`), and, for
     * revokes by source key, how many took a record away (`revoked`, optional). The first receipt
     * of a write with ops by source key always has it, with the five counts; null otherwise.
     */
    val summary: JsonObject? = null,
)

/** The parts of a schema-draft receipt the SDK reads. */
internal data class DraftReceipt(
    val draft: String,
    /** `applied`, or `pending` when the user is to confirm. */
    val outcome: String,
)

/** A slot's schema document, to change and hand back as a draft. */
internal data class SlotSchema(
    /** The slot's schema version: the document's `base_version`. */
    val sv: Long,
    /** The whole document, as the service gives it (`base_version` and, from the service, IDs filled in). */
    val document: JsonObject,
)

/** Headers the SDK sets itself; extra headers may not name them. */
internal val RESERVED_HEADERS =
    listOf("authorization", "content-type", "accept", "user-agent", "x-task-id", "idempotency-key", "prefer")

/** The most tries `retries` may ask for after the first. */
internal const val MAX_RETRIES = 10

/** The longest wait between tries, whatever `Retry-After` says. */
internal const val MAX_WAIT_MS = 60_000L

/** The catalog reads at most this many tables at once. */
private const val TABLES_PER_READ = 10

private val JSON_TYPE = "application/json".toMediaType()

/** One client for every SDK that is given none: OkHttp clients share their pools this way. */
private val defaultHttpClient by lazy { OkHttpClient() }

/**
 * `X-Task-Id` and `Idempotency-Key`: not empty, at most 256 characters, no control characters, no
 * leading or trailing white space (HTTP would strip it on the way).
 */
internal fun checkHeaderText(
    name: String,
    value: String,
) {
    if (value.isEmpty() ||
        value.codePointCount(0, value.length) > 256 ||
        value != value.trim() ||
        value.any { it in '\u0000'..'\u001f' || it in '\u007f'..'\u009f' } ||
        !isWellFormed(value)
    ) {
        throw SaveslotException(
            "invalid_argument",
            "$name must be 1–256 characters, with no control characters and no surrounding white space",
            details = mapOf("header" to name),
        )
    }
}

/** No lone surrogate: the text is valid Unicode, so it has a UTF-8 encoding. */
private fun isWellFormed(s: String): Boolean {
    var i = 0
    while (i < s.length) {
        val c = s[i]
        if (Character.isHighSurrogate(c)) {
            if (i + 1 >= s.length || !Character.isLowSurrogate(s[i + 1])) return false
            i += 2
            continue
        }
        if (Character.isLowSurrogate(c)) return false
        i++
    }
    return true
}

internal class SaveslotClient(
    /** The service's base URL, e.g. `https://saveslot.example.com`. */
    baseUrl: String,
    /** The connection credential. */
    private val credential: String,
    /** Defaults to one client shared by every SDK. */
    httpClient: OkHttpClient? = null,
    /** Milliseconds for one request. */
    timeoutMs: Long = 30_000,
    /** Tries after no answer, 429 or 503 (at most [MAX_RETRIES]). */
    private val retries: Int = 4,
    /** Waits between tries; replaceable in tests. */
    private val sleep: suspend (Long) -> Unit = { delay(it) },
    /** `User-Agent`: the SDK and the connector sending the request. */
    private val userAgent: String? = null,
    /** Extra headers on every request; they cannot replace the SDK's own. */
    headers: Map<String, String> = emptyMap(),
) {
    private val baseUrl: HttpUrl =
        (if (baseUrl.endsWith("/")) baseUrl else "$baseUrl/").toHttpUrlOrNull()
            ?: throw SaveslotException("invalid_config", "the base URL is not a URL")
    private val http: OkHttpClient =
        (httpClient ?: defaultHttpClient).newBuilder().callTimeout(timeoutMs, TimeUnit.MILLISECONDS).build()
    private val headers: Map<String, String> = LinkedHashMap(headers)

    init {
        if (credential.isEmpty()) throw SaveslotException("invalid_config", "the credential is empty")
    }

    /** One slot, its tables over every page; null when the credential cannot see it. */
    suspend fun getSlot(slot: String): SlotSummary? {
        val path = "v1/slots/${encodeUriComponent(slot)}"
        var found: SlotSummary? = null
        val tables = mutableListOf<Pair<String, String>>()
        var cursor: String? = null
        do {
            val reply =
                try {
                    call("GET", if (cursor == null) path else "$path?cursor=${formEncode(cursor)}")
                } catch (e: SaveslotException) {
                    if (e.status == 404) return null
                    throw e
                }
            val slots =
                (reply.asObject()?.get("slots") as? JsonArray)
                    ?: throw SaveslotException("bad_reply", "the catalog answer has no slots")
            val first = slots.firstOrNull() ?: return found?.copy(tables = tables)
            val page = readSlot(first)
            if (found == null) found = page
            tables.addAll(page.tables)
            cursor = reply.asObject()?.text("next_cursor")
        } while (cursor != null)
        return found?.copy(tables = tables)
    }

    /** A slot's schema document (`GET /v1/slots/{slot}/schema`). */
    suspend fun getSchema(slot: String): SlotSchema {
        val reply = call("GET", "v1/slots/${encodeUriComponent(slot)}/schema").asObject()
        val sv = reply?.number("sv")
        val document = reply?.get("document").asObject()
        if (sv == null || document == null || document["tables"] !is JsonArray) {
            throw SaveslotException("bad_reply", "the schema answer has no document")
        }
        return SlotSchema(sv.toLong(), document)
    }

    /** The named tables of a slot. */
    suspend fun getTables(
        slot: String,
        tables: List<String>,
    ): List<TableInfo> {
        val out = mutableListOf<TableInfo>()
        for (part in tables.chunked(TABLES_PER_READ)) {
            val reply = call("GET", "v1/slots/${encodeUriComponent(slot)}/tables?tables=${formEncode(part.joinToString(","))}")
            val listed =
                (reply.asObject()?.get("tables") as? JsonArray)
                    ?: throw SaveslotException("bad_reply", "the catalog answer has no tables")
            listed.forEach { out.add(readTable(it)) }
        }
        return out
    }

    /** One write: `{ sv, ops }`. */
    suspend fun write(
        request: JsonObject,
        options: WriteOptions = WriteOptions(),
    ): WriteReceipt {
        val reply =
            call("POST", "v1/writes", request, writeHeaders(options)).asObject()
                ?: throw SaveslotException("bad_reply", "the write answer is not an object")
        val status = reply.text("status")
        if (status != "saved" && status != "pending") {
            throw SaveslotException("bad_reply", "the write answer has no status")
        }
        val replayed = (reply["replayed"] as? JsonPrimitive)?.booleanOrNull == true
        // A first receipt of a write with ops by source key counts how they ended (04-contract §5.4).
        val keyed = (request["ops"] as? JsonArray)?.any { (it as? JsonObject)?.containsKey("external_key") == true } ?: false
        if (!replayed && keyed && !isSummary(reply["external_key_summary"])) {
            throw SaveslotException("bad_reply", "the write answer has no external_key_summary")
        }
        return WriteReceipt(
            status = status,
            pending = (reply["pending"] as? JsonArray)?.size ?: 0,
            replayed = replayed,
            summary = reply["external_key_summary"] as? JsonObject,
        )
    }

    /** A schema draft. */
    suspend fun submitDraft(
        document: JsonObject,
        options: WriteOptions = WriteOptions(),
    ): DraftReceipt {
        val body = JsonObject(mapOf("document" to document))
        val reply = call("POST", "v1/drafts", body, writeHeaders(options)).asObject()
        val draft = reply?.text("draft")
        val outcome = reply?.text("outcome")
        if (draft == null || (outcome != "applied" && outcome != "pending")) {
            throw SaveslotException("bad_reply", "the draft answer has no draft or outcome")
        }
        return DraftReceipt(draft, outcome)
    }

    private suspend fun call(
        method: String,
        path: String,
        body: JsonElement? = null,
        extra: Map<String, String> = emptyMap(),
    ): JsonElement {
        val url = baseUrl.resolve(path) ?: throw SaveslotException("invalid_argument", "$path is not a path")
        val values = LinkedHashMap<String, String>()
        values.putAll(headers)
        userAgent?.let { values["user-agent"] = it }
        values["accept"] = "application/json"
        if (body != null) values["content-type"] = "application/json"
        values.putAll(extra)
        val sent = sendable(values)
        // Apart from the others, and with no cause: the credential is quoted in no error.
        val bearer = "Bearer $credential"
        if (!canSend(bearer)) {
            throw SaveslotException(
                "invalid_argument",
                "the credential cannot be sent in a header",
                details = mapOf("header" to "Authorization"),
            )
        }
        val headers = sent.newBuilder().addUnsafeNonAscii("authorization", bearer).build()
        val text = body?.toString()
        var attempt = 0
        while (true) {
            val request =
                Request
                    .Builder()
                    .url(url)
                    .headers(headers)
                    .method(method, text?.toRequestBody(JSON_TYPE))
                    .build()
            val response =
                try {
                    execute(request)
                } catch (cause: IOException) {
                    if (attempt < retries) {
                        sleep(backoff(attempt))
                        attempt++
                        continue
                    }
                    throw SaveslotException("unreachable", "$method ${url.encodedPath}: no answer", cause = cause)
                }
            response.use { r ->
                if ((r.code == 429 || r.code == 503) && attempt < retries) {
                    val wait = retryAfter(r.header("retry-after")) ?: backoff(attempt)
                    r.close()
                    sleep(minOf(wait, MAX_WAIT_MS))
                    attempt++
                    return@use null
                }
                return answer(method, url, r)
            }
        }
    }

    private fun answer(
        method: String,
        url: HttpUrl,
        response: Response,
    ): JsonElement {
        val parsed =
            try {
                Json.parseToJsonElement(response.body?.string() ?: "")
            } catch (cause: Exception) {
                throw SaveslotException(
                    "bad_reply",
                    "$method ${url.encodedPath}: the answer is not JSON",
                    status = response.code,
                    cause = cause,
                )
            }
        if (response.isSuccessful) return parsed
        val error = parsed.asObject()?.get("error").asObject()
        val code = error?.text("code")
        if (error == null || code == null) {
            throw SaveslotException("bad_reply", "$method ${url.encodedPath}: status ${response.code}", status = response.code)
        }
        @Suppress("UNCHECKED_CAST")
        throw SaveslotException(
            code,
            error.text("message") ?: code,
            status = response.code,
            details = fromJson(error) as Map<String, Any?>,
        )
    }

    /**
     * Sends the request; a cancelled coroutine cancels the call. The answer's body is read here, on
     * OkHttp's thread, so the caller's thread (the main thread, often) never reads the network. A
     * body that breaks off is read as it came, and found not to be JSON: a bad reply, as in
     * connector-ts.
     */
    private suspend fun execute(request: Request): Response =
        suspendCancellableCoroutine { continuation ->
            val call = http.newCall(request)
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(
                object : Callback {
                    override fun onFailure(
                        call: Call,
                        e: IOException,
                    ) {
                        continuation.resumeWithException(e)
                    }

                    override fun onResponse(
                        call: Call,
                        response: Response,
                    ) {
                        val read =
                            response.use {
                                val type = it.body?.contentType()
                                val bytes =
                                    try {
                                        it.body?.bytes() ?: ByteArray(0)
                                    } catch (_: IOException) {
                                        ByteArray(0)
                                    }
                                it.newBuilder().body(bytes.toResponseBody(type)).build()
                            }
                        continuation.resume(read) { _, value, _ -> value.close() }
                    }
                },
            )
        }
}

/**
 * Every header value as UTF-8 bytes, checked before the first try: a value HTTP cannot carry (a
 * line break in an extra header, say) is the caller's mistake, refused at once. Surrounding spaces
 * and tabs are dropped, as HTTP drops them.
 */
private fun sendable(values: Map<String, String>): Headers {
    val builder = Headers.Builder()
    try {
        for ((name, value) in values) {
            val trimmed = value.trim(' ', '\t')
            if (!canSend(trimmed)) throw IllegalArgumentException("a header value cannot be sent")
            builder.addUnsafeNonAscii(name, trimmed)
        }
    } catch (cause: IllegalArgumentException) {
        throw SaveslotException("invalid_argument", "a header value cannot be sent", cause = cause)
    }
    return builder.build()
}

/** A header value HTTP can carry: no NUL, no line break, and valid Unicode. */
private fun canSend(value: String): Boolean = value.none { it == '\u0000' || it == '\r' || it == '\n' } && isWellFormed(value)

/** `Idempotency-Key` (given, or a new one) and `X-Task-Id` (when given) of a write or a draft. */
private fun writeHeaders(o: WriteOptions): Map<String, String> {
    val key = o.idempotencyKey ?: UUID.randomUUID().toString()
    checkHeaderText("Idempotency-Key", key)
    o.task?.let { checkHeaderText("X-Task-Id", it) }
    return buildMap {
        put("idempotency-key", key)
        o.task?.let { put("x-task-id", it) }
    }
}

private fun readSlot(s: JsonElement): SlotSummary {
    val o = s.asObject()
    val slot = o?.text("slot")
    val sv = o?.number("sv")
    val tables = o?.get("tables") as? JsonArray
    if (slot == null || sv == null || tables == null) {
        throw SaveslotException("bad_reply", "a slot in the catalog answer is not readable")
    }
    return SlotSummary(
        slot = slot,
        slotId = o.text("slot_id") ?: "",
        sv = sv.toLong(),
        timezone = o.text("timezone") ?: "",
        tables =
            tables.map { t ->
                val table = t.asObject()
                (table?.get("table")?.let { plain(it) } ?: "") to (table?.text("kind") ?: "")
            },
    )
}

private fun readTable(t: JsonElement): TableInfo {
    val o = t.asObject()
    val table = o?.text("table")
    val slot = o?.text("slot")
    val sv = o?.number("sv")
    val fields = o?.get("fields") as? JsonArray
    if (table == null || slot == null || sv == null || fields == null) {
        throw SaveslotException("bad_reply", "a table in the catalog answer is not readable")
    }
    return TableInfo(
        slot = slot,
        table = table,
        sv = sv.toLong(),
        kind = o.text("kind") ?: "",
        fields = fields.map { f -> f.asObject()?.get("name")?.let { plain(it) } ?: "" },
        externalKey = (o["external_key"] as? JsonArray)?.map { plain(it) },
    )
}

/** The five outcome counts of `external_key_summary`. */
internal val SUMMARY_COUNTS = listOf("created", "updated", "unchanged", "pending", "skipped")

/** Five outcome counts, each a non-negative integer. */
private fun isSummary(s: JsonElement?): Boolean = s is JsonObject && SUMMARY_COUNTS.all { countOf(s[it]) != null }

/**
 * A count: a JSON number that is a non-negative integer JavaScript holds exactly
 * (`Number.isSafeInteger`), as an `Int` (a larger one is capped there); null for anything else.
 */
internal fun countOf(e: JsonElement?): Int? {
    val n = (e as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull ?: return null
    if (n < 0 || n > MAX_SAFE_INTEGER || n != Math.floor(n)) return null
    return if (n > Int.MAX_VALUE) Int.MAX_VALUE else n.toInt()
}

/** JavaScript's `Number.MAX_SAFE_INTEGER`: 2^53 - 1. */
private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991.0

/** A JSON value as text, as `String(value)` gives it for text and numbers. */
private fun plain(e: JsonElement): String = if (e is JsonPrimitive) e.content else e.toString()

/** Seconds, or an HTTP date; a value that is neither is ignored. */
internal fun retryAfter(header: String?): Long? {
    if (header == null) return null
    val text = header.trim()
    val seconds = if (text.isEmpty()) 0.0 else text.toDoubleOrNull()
    if (seconds != null && seconds.isFinite() && seconds >= 0) return (seconds * 1000).toLong()
    return try {
        val at = ZonedDateTime.parse(text, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant().toEpochMilli()
        maxOf(0L, at - System.currentTimeMillis())
    } catch (_: Exception) {
        null
    }
}

/** 1 s, 2 s, 4 s … at most 30 s. */
private fun backoff(attempt: Int): Long = if (attempt >= 5) 30_000L else minOf(30_000L, 1000L shl attempt)

/** As JavaScript's `encodeURIComponent`: every byte but `A–Z a–z 0–9 - _ . ! ~ * ' ( )` escaped. */
internal fun encodeUriComponent(s: String): String {
    val out = StringBuilder()
    for (b in s.toByteArray(Charsets.UTF_8)) {
        val c = (b.toInt() and 0xff).toChar()
        if (c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c in "-_.!~*'()") {
            out.append(c)
        } else {
            out.append('%').append("%02X".format(b.toInt() and 0xff))
        }
    }
    return out.toString()
}

/** As `URLSearchParams` encodes a value: `application/x-www-form-urlencoded`. */
private fun formEncode(s: String): String = URLEncoder.encode(s, "UTF-8")
