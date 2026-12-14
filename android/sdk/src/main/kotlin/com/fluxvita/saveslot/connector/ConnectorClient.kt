package com.fluxvita.saveslot.connector

// `ConnectorClient`: the SDK's one public entry. It is made only through its builder, which takes
// the connector's manifest, its credential, the service's address and the developer's
// `ConnectorProvider`. `build()` makes the one instance of the process; any file reaches it with
// `ConnectorClient.with()`. It holds the internal `SaveslotClient` and does every saveslot
// operation through it: at `init` it creates the slot the provider declares when it does not exist,
// and checks it and adds the tables and optional fields it lacks when it does, `write` turns the
// developer's `SlotRecord`s into writes: inserts, or writes by source key for a table that declares
// one, and `revoke` tells that the source deleted records, by source key.

import com.fluxvita.saveslot.connector.internal.DraftReceipt
import com.fluxvita.saveslot.connector.internal.MAX_RETRIES
import com.fluxvita.saveslot.connector.internal.NotJsonException
import com.fluxvita.saveslot.connector.internal.RESERVED_HEADERS
import com.fluxvita.saveslot.connector.internal.SaveslotClient
import com.fluxvita.saveslot.connector.internal.TableInfo
import com.fluxvita.saveslot.connector.internal.WriteOptions
import com.fluxvita.saveslot.connector.internal.WriteReceipt
import com.fluxvita.saveslot.connector.internal.checkHeaderText
import com.fluxvita.saveslot.connector.internal.fieldDocument
import com.fluxvita.saveslot.connector.internal.newSlotDocument
import com.fluxvita.saveslot.connector.internal.tableDocument
import com.fluxvita.saveslot.connector.internal.toJson
import com.fluxvita.saveslot.connector.internal.withoutLabels
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient
import java.text.Normalizer

/** Waits between tries: a coroutine delay. */
private val defaultSleep: suspend (Long) -> Unit = { delay(it) }

/** The characters of a bearer token (RFC 6750 §2.1, `b64token`). */
private val TOKEN = Regex("^[A-Za-z0-9\\-._~+/]+=*$")

/** Drafts sent again when another one changed the slot first (`draft_outdated`), before giving up. */
private const val DRAFT_ATTEMPTS = 3

/** A draft adding to the slot that waits for the user's confirmation, and the tables it adds to. */
data class PendingDraft(
    /** The draft's ID. */
    val draft: String,
    /** The declared tables the draft adds, or adds fields to: not written to until it applies. */
    val tables: List<String>,
)

/** What `init` found. */
data class InitResult(
    /**
     * A draft `init` sent to add tables or optional fields, still waiting for the user's
     * confirmation; null when none waits. Its tables are not written to until it applies: call
     * `init()` again to find out.
     */
    val pending: PendingDraft?,
)

/** How a slot differs from what `defineSchema` declares. */
internal class Difference(
    /** The declared tables the slot has, as it has them. */
    val infos: List<TableInfo>,
    /** Declared tables the slot lacks. */
    val missingTables: List<TableDefinition>,
    /** Declared optional fields the slot's tables lack. */
    val missingFields: List<MissingFields>,
    /** What cannot be added: required fields the slot lacks, another source key. */
    val problems: List<Map<String, Any?>>,
)

/** Declared optional fields one of the slot's tables lacks. */
internal class MissingFields(
    val declared: TableDefinition,
    val info: TableInfo,
    val fields: List<FieldDefinition>,
)

class ConnectorClient private constructor(
    /** The connector's manifest, as set on the builder. */
    val manifest: ConnectorManifest,
    private val provider: ConnectorProvider,
    private val client: SaveslotClient,
) {
    /** The declared tables as the service has them, by lower-case name. */
    private val tables = mutableMapOf<String, TableInfo>()

    /** The source key of each declared table that has one, as declared, by lower-case name. */
    private val keys = mutableMapOf<String, List<String>>()
    private val initLock = Mutex()

    /** Whether `init` has succeeded. */
    @Volatile
    var initialized: Boolean = false
        private set

    /** A draft adding to the slot, sent by this instance, that waits for the user's confirmation; or null. */
    @Volatile
    var pending: PendingDraft? = null
        private set

    companion object {
        /** This SDK's version, sent in `User-Agent`. */
        const val SDK_VERSION = "0.1.0"

        /** Ops in one write: more records go in several writes. */
        const val RECORDS_PER_WRITE = 100

        /** The most tries `setRetries` may ask for after the first. */
        const val MAX_RETRIES = com.fluxvita.saveslot.connector.internal.MAX_RETRIES

        /** The longest wait between tries, whatever `Retry-After` says. */
        const val MAX_WAIT_MS = com.fluxvita.saveslot.connector.internal.MAX_WAIT_MS

        /** The one instance, once built. */
        @Volatile
        private var instance: ConnectorClient? = null

        /** Starts setting up the SDK. */
        @JvmStatic
        fun builder(): ConnectorClientBuilder = ConnectorClientBuilder()

        /**
         * The instance `build()` made, from any file: `ConnectorClient.with().write(records)`. Throws
         * `not_built` before `build()`.
         */
        @JvmStatic
        fun with(): ConnectorClient =
            instance ?: throw SaveslotException(
                "not_built",
                "build the SDK first: ConnectorClient.builder()…build()",
            )

        /** Forgets the instance, so the SDK can be built again (with other settings, or in tests). */
        @JvmStatic
        fun reset() {
            instance = null
        }

        /** Called by the builder only. */
        internal fun create(
            manifest: ConnectorManifest,
            provider: ConnectorProvider,
            client: SaveslotClient,
        ): ConnectorClient =
            synchronized(this) {
                if (instance != null) {
                    throw SaveslotException(
                        "already_built",
                        "the SDK is built once per process: use ConnectorClient.with(), or ConnectorClient.reset() first",
                    )
                }
                ConnectorClient(manifest, provider, client).also { instance = it }
            }
    }

    /**
     * Gets the connector ready:
     * 1. asks the provider for its slot and tables (`defineSchema`);
     * 2. reads the slot, which also checks that the service answers and accepts the credential;
     * 3. when the slot does not exist, creates it with all its tables in one schema draft (the
     *    credential needs `saveslot.schema` and must not be limited to other slots);
     * 4. when the slot exists and lacks declared tables, or declared optional fields of its tables,
     *    adds them in one schema draft on the slot's current schema (`base_version`), listing only
     *    the tables it adds or adds fields to, each as the slot has it with the new fields after its
     *    own (the credential needs `saveslot.schema`). When another draft changed the slot first, it
     *    reads the slot again and drafts again on that;
     * 5. checks that every declared table is there with the declared fields and the declared source
     *    key (none when none is declared), and throws `schema_mismatch` when not, changing nothing.
     *    It compares names only, not field types or whether a field is required: a field of another
     *    type in an existing slot shows at `write`, as the service's refusal.
     *
     * Only new tables and new optional fields are added. A declared field the slot lacks that is
     * required, a source key other than the slot's, and every other difference are `schema_mismatch`,
     * found before anything is sent: declare what the slot has, or write to a new slot.
     *
     * A creation that waits for the user's confirmation throws `schema_pending`. A draft adding to
     * the slot that waits for it (the service asks for it when a field is added to a table that has
     * rows) does not: `init` returns it in `pending`, the tables it adds to are not written to
     * (`write` and `revoke` throw `schema_pending`), and the other tables are written as usual.
     * Calling `init` again reads the slot again, without sending the draft again, and clears
     * `pending` once it applied.
     *
     * Every other operation refuses with `not_initialized` until this has succeeded. Calling it
     * again after it succeeded, with nothing pending, does nothing; after it failed, it starts again.
     * Calls made at once run one after the other: the first does the work, the others find it done.
     */
    suspend fun init(): InitResult {
        if (initialized && pending == null) return InitResult(pending = null)
        initLock.withLock {
            if (initialized && pending == null) return InitResult(pending = null)
            val schema = declare()
            createIfMissing(schema)
            loadTables(schema, growIfNeeded(schema))
            initialized = true
            return InitResult(pending)
        }
    }

    /**
     * Writes records grouped by table, at most [RECORDS_PER_WRITE] to a write. Before sending
     * anything, throws `unknown_table` for a table `defineSchema` did not declare, or
     * `invalid_argument` for a key, task or record that cannot be sent (a record with a value JSON
     * cannot carry, such as NaN or an infinity; a record of a table with a source key that lacks a
     * key field or has it null; two records of one table with the same source key). Once sending
     * has started, an error carries `written`: what this call had applied before it (`key_reused`
     * when the service refused a part because its key was used with other records).
     *
     * A record of a table without a source key is a new row: writing it again adds it again, unless
     * the call is repeated with the same [key] within 24 hours. A record of a table with a source key
     * is written by that key: the first time it adds a row, later it updates that row with what
     * changed since it was last delivered, and writing it again unchanged records nothing. A change
     * the user made in saveslot is not overwritten: the source's change waits for the user
     * (`awaiting`). A row the user revoked is not written back (`skipped`).
     *
     * @param key names this write: the same records written again under the same key within 24
     *   hours are applied once, and come back counted in `replayed`. Without it, each call is new.
     *   Each part of the write sends `<key>.<table>.<n>` as its idempotency key, which must be at
     *   most 256 characters: keep the key well under that (a UUID, or a short sync-run name). A
     *   retry must send the same records in the same order under the same key: fix the records of a
     *   run when it starts and keep them, with the key, until the run succeeds. Other records under
     *   a key already used throw `key_reused`, whose `written` says what had been applied.
     * @param task `X-Task-Id`: what the write is part of; defaults to the manifest's `id`.
     */
    suspend fun write(
        records: List<SlotRecord>,
        key: String? = null,
        task: String? = null,
    ): WriteResult {
        ready()
        val byTable = LinkedHashMap<TableInfo, MutableList<JsonObject>>()
        // Per table: the index in `records` of the record each op is made from.
        val indexes = mutableMapOf<TableInfo, MutableList<Int>>()
        // Per keyed table: each source key seen in this call, and the record that had it first.
        val seenKeys = mutableMapOf<TableInfo, MutableMap<String, Int>>()
        for ((index, record) in records.withIndex()) {
            val name = record.table()
            checkNotWaiting(name)
            val info =
                tables[name.lowercase()]
                    ?: throw SaveslotException("unknown_table", "the connector did not declare a table $name")
            val fields = fieldsJson(record.fields(), name, index, finite = true)
            keys[name.lowercase()]?.let { key ->
                val seen = seenKeys.getOrPut(info) { mutableMapOf() }
                val id = keyOf(fields, key, name, index)
                seen[id]?.let { first ->
                    throw SaveslotException(
                        "invalid_argument",
                        "records $first and $index (table $name) have the same source key: send each " +
                            "record once in a write",
                        details = mapOf("table" to name, "records" to listOf(first, index)),
                    )
                }
                seen[id] = index
            }
            byTable.getOrPut(info) { mutableListOf() }.add(fields)
            indexes.getOrPut(info) { mutableListOf() }.add(index)
        }
        val writeTask = task ?: manifest.id
        checkHeaderText("X-Task-Id", writeTask)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        data class Part(
            val info: TableInfo,
            val ops: List<JsonElement>,
            /** The index in `records` of the record each op was made from. */
            val indexes: List<Int>,
            val key: String?,
        )
        val parts = mutableListOf<Part>()
        for ((info, fields) in byTable) {
            val table = "${info.slot}.${info.table}"
            val tableKey = keys[info.table.lowercase()]
            val ops = fields.map { if (tableKey == null) insert(table, it) else keyedUpdate(table, tableKey, it) }
            val from = indexes.getValue(info).chunked(RECORDS_PER_WRITE)
            for ((n, chunk) in ops.chunked(RECORDS_PER_WRITE).withIndex()) {
                val partKey = key?.let { "$it.${info.table}.$n" }
                partKey?.let { checkHeaderText("Idempotency-Key", it) }
                parts.add(Part(info, chunk, from[n], partKey))
            }
        }
        var result = WriteResult(records = records.size)
        for ((n, part) in parts.withIndex()) {
            val receipt: WriteReceipt =
                try {
                    client.write(
                        buildJsonObject {
                            put("sv", part.info.sv)
                            put("ops", buildJsonArray { part.ops.forEach { add(it) } })
                        },
                        WriteOptions(idempotencyKey = part.key, task = writeTask),
                    )
                } catch (e: SaveslotException) {
                    throw partError(e, result, n, parts.size, part.indexes)
                }
            result =
                when {
                    receipt.replayed -> result.copy(replayed = result.replayed + part.ops.size)
                    part.info.table.lowercase() in keys -> {
                        val c = keyedOutcomes(receipt)
                        result.copy(
                            created = result.created + c.getValue("created"),
                            updated = result.updated + c.getValue("updated"),
                            unchanged = result.unchanged + c.getValue("unchanged"),
                            awaiting = result.awaiting + c.getValue("pending"),
                            skipped = result.skipped + c.getValue("skipped"),
                        )
                    }
                    else -> result.copy(created = result.created + part.ops.size)
                }
            result = result.copy(pending = result.pending + receipt.pending)
        }
        return result
    }

    /**
     * Tells that the source deleted these records: one revoke by source key for each, grouped by
     * table, at most [RECORDS_PER_WRITE] to a write. Each record names its table and the values of
     * the table's source key (other fields are ignored). Only tables that declare a source key can
     * be revoked from. connector-core takes revokes by source key; the service does not yet and
     * refuses them.
     *
     * Before sending anything, throws `unknown_table` for a table `defineSchema` did not declare,
     * or `invalid_argument` for a record of a table without a source key, a record that lacks a key
     * field or has it null, or a key or task that cannot be sent. Once sending has started, an
     * error carries `written`, as for [write]; it counts only `records`.
     *
     * @param key makes a retry safe, as for [write]. Each part sends `<key>.revoke.<table>.<n>` as
     *   its idempotency key. A record that was not there, or already revoked, is counted in
     *   `absent`.
     * @param task `X-Task-Id`: what the revoke is part of; defaults to the manifest's `id`.
     */
    suspend fun revoke(
        records: List<SlotRecord>,
        key: String? = null,
        task: String? = null,
    ): RevokeResult {
        ready()
        val byTable = LinkedHashMap<TableInfo, MutableList<JsonObject>>()
        // Per table: the index in `records` of the record each op is made from.
        val indexes = mutableMapOf<TableInfo, MutableList<Int>>()
        for ((index, record) in records.withIndex()) {
            val name = record.table()
            checkNotWaiting(name)
            val info =
                tables[name.lowercase()]
                    ?: throw SaveslotException("unknown_table", "the connector did not declare a table $name")
            val tableKey =
                keys[name.lowercase()]
                    ?: throw SaveslotException(
                        "invalid_argument",
                        "record $index (table $name): only a table with a source key can be revoked from",
                        details = mapOf("table" to name, "record" to index),
                    )
            val fields = fieldsJson(record.fields().filterKeys { it in tableKey }, name, index)
            keyOf(fields, tableKey, name, index)
            indexes.getOrPut(info) { mutableListOf() }.add(index)
            byTable.getOrPut(info) { mutableListOf() }.add(
                buildJsonObject {
                    put("intent", "revoke")
                    put("table", "${info.slot}.${info.table}")
                    put("external_key", JsonObject(tableKey.associateWith { fields.getValue(it) }))
                },
            )
        }
        val revokeTask = task ?: manifest.id
        checkHeaderText("X-Task-Id", revokeTask)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        data class Part(
            val info: TableInfo,
            val ops: List<JsonElement>,
            /** The index in `records` of the record each op was made from. */
            val indexes: List<Int>,
            val key: String?,
        )
        val parts = mutableListOf<Part>()
        for ((info, ops) in byTable) {
            val from = indexes.getValue(info).chunked(RECORDS_PER_WRITE)
            for ((n, chunk) in ops.chunked(RECORDS_PER_WRITE).withIndex()) {
                val partKey = key?.let { "$it.revoke.${info.table}.$n" }
                partKey?.let { checkHeaderText("Idempotency-Key", it) }
                parts.add(Part(info, chunk, from[n], partKey))
            }
        }
        var result = RevokeResult(records = records.size)
        for ((n, part) in parts.withIndex()) {
            val receipt: WriteReceipt =
                try {
                    client.write(
                        buildJsonObject {
                            put("sv", part.info.sv)
                            put("ops", buildJsonArray { part.ops.forEach { add(it) } })
                        },
                        WriteOptions(idempotencyKey = part.key, task = revokeTask),
                    )
                } catch (e: SaveslotException) {
                    throw partError(e, WriteResult(records = records.size), n, parts.size, part.indexes)
                }
            result =
                if (receipt.replayed) {
                    result.copy(replayed = result.replayed + part.ops.size)
                } else {
                    val revoked = revokedCount(receipt)
                    result.copy(revoked = result.revoked + revoked, absent = result.absent + part.ops.size - revoked)
                }
        }
        return result
    }

    private fun declare(): DeclaredSchema = provider.defineSchema(SchemaBuilder()).declared()

    private suspend fun createIfMissing(schema: DeclaredSchema) {
        if (client.getSlot(schema.slot) != null) return
        val receipt = submit(newSlotDocument(schema))
        if (receipt.outcome != "applied") {
            throw SaveslotException(
                "schema_pending",
                "creating the slot ${schema.slot} waits for the user's confirmation",
                details = mapOf("draft" to receipt.draft) + (receipt.outcome?.let { mapOf("outcome" to it) } ?: emptyMap()),
            )
        }
    }

    /** A schema draft; without labels when the service refuses them. */
    private suspend fun submit(document: JsonObject): DraftReceipt =
        try {
            client.submitDraft(document, WriteOptions(task = manifest.id))
        } catch (e: SaveslotException) {
            // The service itself keeps no labels (only connector-core does) and refuses the key: the
            // draft is sent without them.
            if (!refusesLabels(e)) throw e
            client.submitDraft(withoutLabels(document), WriteOptions(task = manifest.id))
        }

    /**
     * Adds the declared tables, and the declared optional fields of its tables, that the slot lacks,
     * in one draft on its current schema. Anything else that differs is `schema_mismatch`, before
     * anything is sent. Not sent again while a draft this instance sent waits for the user. The
     * slot as last read, when no draft was applied since: what [loadTables] takes.
     */
    private suspend fun growIfNeeded(schema: DeclaredSchema): Difference? {
        var attempt = 1
        while (true) {
            val diff = compare(schema)
            if (diff.problems.isNotEmpty()) throw mismatch(schema.slot, diff.problems)
            if (diff.missingTables.isEmpty() && diff.missingFields.isEmpty()) {
                pending = null
                return diff
            }
            if (pending != null) return diff
            val document = client.getSchema(schema.slot).document
            val tables = (document["tables"] as JsonArray).filterIsInstance<JsonObject>()
            val listed = mutableListOf<JsonElement>()
            for (missing in diff.missingFields) {
                val table =
                    tables.find { (it["name"] as? JsonPrimitive)?.takeIf { n -> n.isString }?.content?.lowercase() == missing.info.table.lowercase() }
                val fields = table?.get("fields") as? JsonArray
                if (table == null || fields == null) {
                    throw SaveslotException("bad_reply", "the schema of the slot ${schema.slot} has no table ${missing.info.table}")
                }
                listed.add(JsonObject(table + ("fields" to JsonArray(fields + missing.fields.map(::fieldDocument)))))
            }
            for (t in diff.missingTables) listed.add(tableDocument(t))
            val receipt =
                try {
                    submit(JsonObject(document + ("tables" to JsonArray(listed))))
                } catch (e: SaveslotException) {
                    // Another draft changed the slot since it was read (another installation of the
                    // connector adding the same): read it again, and draft again on what it has now.
                    if (attempt < DRAFT_ATTEMPTS && changedMeanwhile(e)) {
                        attempt++
                        continue
                    }
                    throw e
                }
            if (receipt.outcome == "applied") return null
            pending =
                PendingDraft(
                    draft = receipt.draft,
                    tables = diff.missingFields.map { it.declared.name } + diff.missingTables.map { it.name },
                )
            return diff
        }
    }

    /**
     * How the slot differs from what `defineSchema` declares: what can be added (declared tables it
     * lacks, declared optional fields its tables lack) and what cannot (`problems`).
     */
    private suspend fun compare(schema: DeclaredSchema): Difference {
        val slot =
            client.getSlot(schema.slot)
                ?: throw SaveslotException(
                    "schema_mismatch",
                    "the slot ${schema.slot} cannot be read",
                    details = mapOf("slot" to schema.slot),
                )
        val present = schema.tables.filter { t -> slot.tables.any { it.first.lowercase() == t.name.lowercase() } }
        val infos = client.getTables(schema.slot, present.map { it.name })
        val missingTables = mutableListOf<TableDefinition>()
        val missingFields = mutableListOf<MissingFields>()
        val problems = mutableListOf<Map<String, Any?>>()
        for (declared in schema.tables) {
            val info = infos.find { it.table.lowercase() == declared.name.lowercase() }
            if (info == null) {
                missingTables.add(declared)
                continue
            }
            val have = info.fields.map { it.lowercase() }.toSet()
            val missing = declared.fields.filter { it.name.lowercase() !in have }
            val required = missing.filter { it.required == true }.map { it.name }
            if (required.isNotEmpty()) {
                problems.add(mapOf("table" to declared.name, "missingFields" to required, "required" to true))
            }
            val optional = missing.filter { it.required != true }
            if (optional.isNotEmpty()) missingFields.add(MissingFields(declared, info, optional))
            if (!sameFields(declared.externalKey, info.externalKey)) {
                problems.add(
                    mapOf(
                        "table" to declared.name,
                        "externalKey" to mapOf("declared" to declared.externalKey, "slot" to info.externalKey),
                    ),
                )
            }
        }
        return Difference(infos, missingTables, missingFields, problems)
    }

    /** Takes the slot's tables ([read], or read now), once nothing that cannot wait differs. */
    private suspend fun loadTables(
        schema: DeclaredSchema,
        read: Difference?,
    ) {
        val diff = read ?: compare(schema)
        val waiting = (pending?.tables ?: emptyList()).map { it.lowercase() }.toSet()
        val problems = diff.problems.toMutableList()
        for (t in diff.missingTables) {
            if (t.name.lowercase() !in waiting) problems.add(mapOf("table" to t.name, "missing" to true))
        }
        for (m in diff.missingFields) {
            if (m.declared.name.lowercase() !in waiting) {
                problems.add(mapOf("table" to m.declared.name, "missingFields" to m.fields.map { it.name }))
            }
        }
        if (problems.isNotEmpty()) throw mismatch(schema.slot, problems)
        tables.clear()
        for (info in diff.infos) tables[info.table.lowercase()] = info
        keys.clear()
        for (declared in schema.tables) declared.externalKey?.let { keys[declared.name.lowercase()] = it }
    }

    /** `schema_pending` for a table a draft waiting for the user adds, or adds fields to. */
    private fun checkNotWaiting(table: String) {
        val pending = pending ?: return
        if (pending.tables.none { it.lowercase() == table.lowercase() }) return
        throw SaveslotException(
            "schema_pending",
            "the table $table is not written to until the draft adding to it is confirmed: call init() again to find out",
            details = mapOf("draft" to pending.draft, "table" to table),
        )
    }

    private fun ready() {
        if (!initialized) throw SaveslotException("not_initialized", "call init() first")
    }
}

/** `schema_mismatch`: what the slot lacks or has otherwise, that `init` does not add. */
private fun mismatch(
    slot: String,
    problems: List<Map<String, Any?>>,
) = SaveslotException(
    "schema_mismatch",
    "the slot $slot lacks tables or fields defineSchema declares that cannot be added (a required " +
        "field), or has another source key: only new tables and new optional fields are added to an " +
        "existing slot; declare what the slot has, or write to a new slot",
    details = mapOf("tables" to problems),
)

/** A draft refused because the slot changed since it was read, or already has what it adds. */
private fun changedMeanwhile(e: SaveslotException): Boolean =
    e.code == "draft_outdated" || (e.code == "invalid_argument" && e.details?.get("reason") == "no_change")

/** A refusal of a draft for its `labels`: a service that does not take the key. */
private fun refusesLabels(e: SaveslotException): Boolean {
    if (e.code != "invalid_argument") return false
    // An unknown key, not a label refused for its value: a service that keeps labels and refuses one
    // is told as it is, rather than all of them dropped.
    if (e.details?.get("reason") != "malformed") return false
    val param = e.details["param"]
    return param is String && LABELS_PARAM.containsMatchIn(param)
}

private val LABELS_PARAM = Regex("(^|/)labels$")

/** An insert of one record's fields into `slot.table`. */
private fun insert(
    table: String,
    set: JsonElement,
): JsonObject =
    buildJsonObject {
        put("intent", "insert")
        put("table", table)
        put("set", set)
    }

/**
 * A write by source key of one record: the key fields in `external_key`, the rest in `set`, as
 * `update` (no row, no ver). The record has every key field, not null: checked before.
 */
private fun keyedUpdate(
    table: String,
    key: List<String>,
    fields: JsonObject,
): JsonObject =
    buildJsonObject {
        put("intent", "update")
        put("table", table)
        put("external_key", JsonObject(fields.filterKeys { it in key }))
        put("set", JsonObject(fields.filterKeys { it !in key }))
    }

/** The outcomes of writes by source key this SDK counts. */
private val OUTCOMES = listOf("created", "updated", "unchanged", "pending", "skipped")

/**
 * How a write's ops by source key ended: from `external_key_summary`, or, without it, from each
 * op's `outcome`. A count that is not a whole number is 0, an outcome this SDK does not know is
 * counted in none: a later service that adds an outcome does not make `write` fail.
 */
private fun keyedOutcomes(receipt: WriteReceipt): Map<String, Int> {
    val counts = OUTCOMES.associateWith { 0 }.toMutableMap()
    val summary = receipt.summary
    if (summary != null) {
        for (o in OUTCOMES) {
            val n = (summary[o] as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toIntOrNull()
            if (n != null && n > 0) counts[o] = n
        }
        return counts
    }
    for (outcome in receipt.outcomes) {
        val o = (outcome as? JsonPrimitive)?.takeIf { it.isString }?.content
        if (o != null && o in counts) counts[o] = counts.getValue(o) + 1
    }
    return counts
}

/**
 * How many of a write's revokes by source key took a record away: `external_key_summary.revoked`.
 * Absent, or not a whole number, is 0, as in [keyedOutcomes].
 */
private fun revokedCount(receipt: WriteReceipt): Int {
    val n = (receipt.summary?.get("revoked") as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toIntOrNull()
    return if (n != null && n > 0) n else 0
}

/** Whether two lists name the same fields, regardless of order and ASCII case; null is none. */
private fun sameFields(
    a: List<String>?,
    b: List<String>?,
): Boolean {
    fun norm(l: List<String>?) = (l ?: emptyList()).map { it.lowercase() }.sorted()
    return norm(a) == norm(b)
}

/**
 * A record's source key, as one text to compare by: its key fields' values in the key's order,
 * text in NFC (the service compares keys as it compares values: text after NFC, code point by code
 * point). `invalid_argument` naming the record when a key field is missing or null.
 */
private fun keyOf(
    fields: JsonObject,
    key: List<String>,
    table: String,
    index: Int,
): String {
    val values =
        key.map { field ->
            val value = fields[field]
            if (value == null || value is JsonNull) {
                throw SaveslotException(
                    "invalid_argument",
                    "record $index (table $table) has no value for $field, a field of the table's " +
                        "source key: every key field needs one",
                    details = mapOf("table" to table, "record" to index, "field" to field),
                )
            }
            if (value is JsonPrimitive && value.isString) {
                JsonPrimitive(Normalizer.normalize(value.content, Normalizer.Form.NFC))
            } else {
                value
            }
        }
    return JsonArray(values).toString()
}

/**
 * A record's fields as JSON, or `invalid_argument` naming the record (its table and index). With
 * [finite], as for a record to write, a number that is not finite (NaN, an infinity) is refused too;
 * without, as for a revoke's key fields, it is `null`, as connector-ts sends it.
 */
private fun fieldsJson(
    fields: Map<String, Any?>,
    table: String,
    index: Int,
    finite: Boolean = false,
): JsonObject =
    try {
        toJson(fields, finite) as JsonObject
    } catch (cause: NotJsonException) {
        throw SaveslotException(
            "invalid_argument",
            "record $index (table $table) has a value JSON cannot carry (${cause.message})",
            details = mapOf("table" to table, "record" to index),
            cause = cause,
        )
    }

/**
 * The ops a refusal from the service names, by their index in the write (`ops/<i>` in `param` or in
 * a detail's `path`, a detail's `op`, the `ops` of `duplicate_external_key`).
 */
private fun namedOps(error: Map<String, Any?>?): List<Int> {
    if (error == null) return emptyList()
    val found = mutableListOf<Int>()
    fun fromPath(p: Any?) {
        val m = (p as? String)?.let { OP_PATH.find(it) } ?: return
        m.groupValues[1].toIntOrNull()?.let { found.add(it) }
    }
    fun fromIndex(i: Any?) {
        // As `Number.isSafeInteger`: a whole number, 2.0 included.
        val n =
            when (i) {
                is Long -> i
                is Int -> i.toLong()
                is Double -> if (i == Math.rint(i) && !i.isInfinite()) i.toLong() else null
                else -> null
            }
        if (n != null && n >= 0 && n <= Int.MAX_VALUE) found.add(n.toInt())
    }
    fromPath(error["param"])
    (error["ops"] as? List<*>)?.forEach { fromIndex(it) }
    (error["details"] as? List<*>)?.forEach { d ->
        val detail = d as? Map<*, *> ?: return@forEach
        fromIndex(detail["op"])
        fromPath(detail["path"])
    }
    return found
}

private val OP_PATH = Regex("^ops/(\\d+)(?:/|$)")

/**
 * An error from part [n] of a write, with what the call had applied before it, and the records (by
 * their index in the call, from [indexes]) whose ops the refusal names. A part the service refused
 * because its key was used with other records is `key_reused`.
 */
private fun partError(
    e: SaveslotException,
    written: WriteResult,
    n: Int,
    total: Int,
    indexes: List<Int>,
): SaveslotException {
    val records = namedOps(e.details).filter { it < indexes.size }.map { indexes[it] }.toSortedSet().toList()
    val named = records.ifEmpty { null }
    if (e.code == "invalid_argument" && e.details?.get("reason") == "idempotency_key_reuse") {
        return SaveslotException(
            "key_reused",
            "this key was used before with other records: write ${n + 1} of $total was refused, " +
                "the $n before it are applied; retry with the records first sent under this key, in " +
                "the same order, or write the rest under a new key",
            status = e.status,
            details = e.details,
            written = written,
            cause = e,
            records = named,
        )
    }
    val which =
        if (records.isEmpty()) {
            ""
        } else {
            " (write ${n + 1} of $total; record${if (records.size == 1) "" else "s"} ${records.joinToString(", ")})"
        }
    return SaveslotException(e.code, "${e.message ?: e.code}$which", e.status, e.details, written, e.cause ?: e, named)
}

/** Sets up a [ConnectorClient]. Each setter returns the builder, so calls can be chained. */
class ConnectorClientBuilder internal constructor() {
    private var manifest: ConnectorManifest? = null
    private var credential: String? = null
    private var baseUrl: String? = null
    private var provider: ConnectorProvider? = null
    private var headers: Map<String, String> = emptyMap()
    private var httpClient: OkHttpClient? = null
    private var timeoutMs: Long? = null
    private var retries: Int? = null
    private var sleep: (suspend (Long) -> Unit)? = null

    /** The connector's description of itself. Required. */
    fun setManifest(manifest: ConnectorManifest) = apply { this.manifest = manifest }

    /**
     * The connection credential for this connector. Required. Give it `saveslot.schema` when `init`
     * has a slot to create.
     */
    fun setCredential(credential: String) = apply { this.credential = credential }

    /** The service's base URL. Required. */
    fun setBaseUrl(baseUrl: String) = apply { this.baseUrl = baseUrl }

    /** The developer's implementation: the slot and tables the connector writes to. Required. */
    fun setProvider(provider: ConnectorProvider) = apply { this.provider = provider }

    /**
     * Extra headers on every request, e.g. a tracing header a gateway needs. They cannot name the
     * SDK's own: `Authorization`, `Content-Type`, `Accept`, `User-Agent`, `X-Task-Id`,
     * `Idempotency-Key`, `Prefer`.
     */
    fun setHeaders(headers: Map<String, String>) = apply { this.headers = LinkedHashMap(headers) }

    /** The OkHttp client to call the service with; defaults to one the SDK makes. */
    fun setHttpClient(httpClient: OkHttpClient) = apply { this.httpClient = httpClient }

    /** Milliseconds for one request: above 0 (default 30 000). */
    fun setTimeout(ms: Long) = apply { this.timeoutMs = ms }

    /** Tries after no answer, 429 or 503: from 0 to [ConnectorClient.MAX_RETRIES] (default 4). */
    fun setRetries(retries: Int) = apply { this.retries = retries }

    /** Waits between tries; tests replace it. */
    internal fun setSleep(sleep: suspend (Long) -> Unit) = apply { this.sleep = sleep }

    /** Checks the settings and makes the SDK. Throws `invalid_config`, naming what is wrong. */
    fun build(): ConnectorClient {
        val manifest = checkManifest(manifest)
        val credential = credential
        if (credential.isNullOrEmpty()) throw invalid("credential", "the credential is not set")
        if (!TOKEN.matches(credential)) {
            // The message does not quote it: the credential is in no error.
            throw invalid(
                "credential",
                "the credential has characters a token cannot have (white space, a line break, …)",
            )
        }
        val baseUrl = baseUrl
        if (baseUrl.isNullOrEmpty()) throw invalid("baseUrl", "the base URL is not set")
        val provider = provider ?: throw invalid("provider", "the provider is not set")
        timeoutMs?.let { if (it <= 0) throw invalid("timeout", "the timeout must be a whole number of milliseconds above 0") }
        retries?.let { if (it < 0 || it > MAX_RETRIES) throw invalid("retries", "retries must be a whole number from 0 to $MAX_RETRIES") }
        val lower = LinkedHashMap<String, String>()
        for ((name, value) in headers) {
            if (name.lowercase() in RESERVED_HEADERS) throw invalid("headers.$name", "the SDK sets $name itself")
            lower[name.lowercase()] = value
        }
        val client =
            SaveslotClient(
                baseUrl = baseUrl,
                credential = credential,
                httpClient = httpClient,
                timeoutMs = timeoutMs ?: 30_000,
                retries = retries ?: 4,
                sleep = sleep ?: defaultSleep,
                userAgent = "saveslot-connector-android/${ConnectorClient.SDK_VERSION} (${manifest.id}/${manifest.version})",
                headers = lower,
            )
        return ConnectorClient.create(manifest, provider, client)
    }
}

/** A copy of the manifest, once its required fields are there and its platforms are valid. */
private fun checkManifest(m: ConnectorManifest?): ConnectorManifest {
    if (m == null) throw invalid("manifest", "the manifest is not set")
    for ((field, value) in listOf(
        "id" to m.id,
        "name" to m.name,
        "description" to m.description,
        "logo" to m.logo,
        "version" to m.version,
        "publisher" to m.publisher,
    )) {
        if (value.isBlank()) throw invalid("manifest.$field", "the manifest has no $field")
    }
    if (m.platforms.isEmpty()) throw invalid("manifest.platforms", "the manifest needs at least one platform")
    val seen = LinkedHashSet<ConnectorPlatform>()
    for (p in m.platforms) {
        if (!seen.add(p)) throw invalid("manifest.platforms", "the platform ${p.value} is listed twice")
    }
    val given = m.packages ?: emptyMap()
    for (p in seen) {
        if (p == ConnectorPlatform.CLOUD) continue
        val value = given[p]
        if (value.isNullOrBlank()) throw invalid("manifest.packages.${p.value}", "the platform ${p.value} needs its package address")
    }
    for (p in given.keys) {
        if (p !in seen || p == ConnectorPlatform.CLOUD) {
            throw invalid("manifest.packages.${p.value}", "a package address for ${p.value}, which is not listed")
        }
    }
    return m.copy(
        platforms = java.util.Collections.unmodifiableList(seen.toList()),
        packages = m.packages?.let { java.util.Collections.unmodifiableMap(LinkedHashMap(it)) },
    )
}

private fun invalid(
    field: String,
    message: String,
) = SaveslotException("invalid_config", message, details = mapOf("field" to field))
