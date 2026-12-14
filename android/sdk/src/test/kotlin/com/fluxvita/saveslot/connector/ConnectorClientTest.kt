package com.fluxvita.saveslot.connector

// `ConnectorClient` against a fake service, as connector-ts's connector-client.test.ts. The fake
// refuses what today's service refuses (a draft with `aliases`: 501 `not_in_this_version`), takes a
// draft on the slot's version that adds tables and fields (`draft_outdated` on another version),
// gives the slot's schema document, lists tables with `kind` `base` and their source key, replays a write
// sent again under its key (and refuses other content under it as `invalid_argument` /
// `idempotency_key_reuse`). Writes by source key end as the real service's would for a row nobody
// else touched (created the first time, unchanged when the same, updated when not), or as `byKey`
// says for a key; a revoke by source key takes away the row its key found, and counts it in
// `external_key_summary.revoked`. `changes` rewrites its answers on a path, as a later service would give them.

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.URLDecoder

private val MANIFEST =
    ConnectorManifest(
        id = "com.example.mail",
        name = "Mail",
        description = "Messages from a mailbox.",
        logo = "https://example.com/mail.png",
        version = "1.2.0",
        publisher = "Example",
        platforms = listOf(ConnectorPlatform.CLOUD),
    )

private val MESSAGES =
    TableDefinition(
        name = "messages",
        description = "One message received",
        time = TableTime.Event("received_at"),
        fields =
            listOf(
                FieldDefinition("message_id", FieldType.TEXT, "The Message-ID", required = true),
                FieldDefinition("received_at", FieldType.ZONED_DATETIME, "When received", required = true),
                FieldDefinition("subject", FieldType.TEXT, "The subject"),
            ),
    )

private val NOTES =
    TableDefinition(
        name = "notes",
        description = "A note about the mailbox",
        time = TableTime.None,
        fields = listOf(FieldDefinition("text", FieldType.TEXT, "The note")),
    )

private class MailProvider(
    private val tables: List<TableDefinition> = listOf(MESSAGES, NOTES),
) : ConnectorProvider {
    override fun defineSchema(schema: SchemaBuilder): SchemaBuilder {
        schema.addSlot("mail", "Asia/Shanghai")
        tables.forEach { schema.addTable(it) }
        return schema
    }
}

private class SchemaOf(
    private val define: (SchemaBuilder) -> SchemaBuilder,
) : ConnectorProvider {
    override fun defineSchema(schema: SchemaBuilder) = define(schema)
}

private class MailMessage(
    private val id: String,
    private val subject: String,
) : SlotRecord() {
    override fun table() = "messages"

    override fun fields() =
        mapOf(
            "message_id" to id,
            "received_at" to "2026-11-18T09:00:00+08:00[Asia/Shanghai]",
            "subject" to subject,
        )
}

private class Note(
    text: String,
    extra: Map<String, Any?> = emptyMap(),
) : SlotRecord() {
    private val fields = linkedMapOf<String, Any?>("text" to text).apply { putAll(extra) }

    override fun table() = "notes"

    override fun fields() = fields
}

private data class FakeTable(
    val table: String,
    val fields: List<String>,
    val externalKey: List<String>? = null,
)

private data class SlotState(
    val sv: Int,
    val tables: List<FakeTable>,
)

private fun mailState() =
    SlotState(
        sv = 3,
        tables =
            listOf(
                FakeTable("messages", listOf("message_id", "received_at", "subject")),
                FakeTable("notes", listOf("text")),
            ),
    )

/**
 * A service holding at most the slot `mail`, as `state` says; a draft creates it, or adds tables and
 * fields to it on its version.
 */
private class FakeService(
    state: SlotState?,
    private val draftOutcome: String = "applied",
    /** How a draft on the slot's version ends. */
    private val growOutcome: String = "applied",
    /**
     * Before the first draft on the slot's version: another installation adds the same first, so
     * that draft is outdated.
     */
    private var raced: Boolean = false,
    /** Every draft is refused as outdated. */
    private val outdated: Boolean = false,
    /** A draft with `labels` is refused as the service itself refuses the key. */
    private val refuseLabels: Boolean = false,
    /** A field value the fake refuses as `validation_failed`, naming the op that has it. */
    private val invalid: JsonElement? = null,
    /** A revoke refused as `malformed`, naming the op at this index of its write. */
    private val refuseRevokeOp: Int? = null,
    statuses: List<Int> = emptyList(),
    /** How a write by this source key (its `external_key`) ends, other than by comparison. */
    private val byKey: Map<JsonElement, String> = emptyMap(),
    /** Answers to a path as a later service gives them. */
    private val changes: Map<String, (JsonObject) -> JsonObject> = emptyMap(),
) {
    /** The slot as the service has it; a test changes it as the user would. */
    var slot = state
    private val statuses = ArrayDeque(statuses)
    private val keys = mutableMapOf<String, Pair<String, String>>()

    /** Per table and source key: the `set` last delivered. */
    private val delivered = mutableMapOf<JsonElement, JsonElement?>()
    val seen = mutableListOf<Seen>()
    val http = fakeHttp(seen) { answer(it) }

    private fun answer(req: Seen): Answer {
        val answer = route(req)
        val change = changes[req.path.substringBefore("?")]
        if (change == null || answer !is Answer.Reply || answer.status != 200) return answer
        return answer.copy(body = change(json(answer.body!!).jsonObject).toString())
    }

    fun posts() = seen.filter { it.method == "POST" }

    private fun later(param: String) = reply(501, """{"error":{"code":"not_in_this_version","param":"$param","message":"$param"}}""")

    private fun route(req: Seen): Answer {
        val status = statuses.removeFirstOrNull()
        if (status != null && status != 200) {
            return reply(status, """{"error":{"code":"unauthenticated","message":"not valid"}}""")
        }
        val path = req.path.substringBefore("?")
        val current = slot
        if (path == "/v1/slots/mail") {
            if (current == null) return reply(404, """{"error":{"code":"not_found"}}""")
            val tables = current.tables.joinToString(",") { """{"table":"${it.table}","kind":"base","description":""}""" }
            return reply(
                200,
                """{"level":"list","total":1,"slots":[{"slot":"mail","slot_id":"sl_mail","sv":${current.sv},"timezone":"Asia/Shanghai","tables":[$tables]}]}""",
            )
        }
        if (path == "/v1/slots/mail/tables" && current != null) {
            val names = URLDecoder.decode(req.path.substringAfter("tables="), "UTF-8").split(",")
            val tables = names.map { n -> current.tables.find { it.table == n } }
            if (tables.any { it == null }) return reply(404, """{"error":{"code":"unknown_table"}}""")
            val listed =
                tables.joinToString(",") { t ->
                    val fields = t!!.fields.joinToString(",") { """{"name":"$it","type":"text","description":"$it"}""" }
                    val key = t.externalKey?.let { k -> ""","external_key":[${k.joinToString(",") { "\"$it\"" }}]""" } ?: ""
                    """{"table":"${t.table}","slot":"mail","sv":${current.sv},"timezone":"Asia/Shanghai","kind":"base","description":"","fields":[$fields]$key}"""
                }
            return reply(200, """{"level":"table","tables":[$listed]}""")
        }
        if (path == "/v1/slots/mail/schema" && current != null) {
            val tables =
                current.tables.joinToString(",") { t ->
                    val fields = t.fields.joinToString(",") { """{"name":"$it","id":"f_$it","type":"text"}""" }
                    val key = t.externalKey?.let { k -> ""","external_key":[${k.joinToString(",") { "\"$it\"" }}]""" } ?: ""
                    """{"name":"${t.table}","id":"t_${t.table}","kind":"base","fields":[$fields]$key}"""
                }
            return reply(
                200,
                """{"level":"schema","slot":"mail","sv":${current.sv},"document":{"slot":"mail","base_version":${current.sv},"timezone":"Asia/Shanghai","tables":[$tables]}}""",
            )
        }
        if (path == "/v1/drafts" && outdated) {
            return reply(409, """{"error":{"code":"draft_outdated","reason":"base_version","message":"x"}}""")
        }
        if (path == "/v1/drafts" && refuseLabels) {
            val listed = req.body!!.jsonObject["document"]!!.jsonObject["tables"]!!.jsonArray.map { it.jsonObject }
            for ((i, t) in listed.withIndex()) {
                if ("labels" in t) {
                    return reply(
                        400,
                        """{"error":{"code":"invalid_argument","reason":"malformed","param":"tables/$i/labels","message":"unknown key"}}""",
                    )
                }
                for ((j, f) in t["fields"]!!.jsonArray.withIndex()) {
                    if ("labels" in f.jsonObject) {
                        return reply(
                            400,
                            """{"error":{"code":"invalid_argument","reason":"malformed","param":"tables/$i/fields/$j/labels","message":"unknown key"}}""",
                        )
                    }
                }
            }
        }
        if (path == "/v1/drafts" && req.body!!.jsonObject["document"]!!.jsonObject["base_version"] != JsonNull) {
            val document = req.body!!.jsonObject["document"]!!.jsonObject
            if (current == null) return reply(404, """{"error":{"code":"not_found","message":"no slot"}}""")
            fun grow(s: SlotState): SlotState {
                val tables = s.tables.toMutableList()
                for (t in document["tables"]!!.jsonArray.map { it.jsonObject }) {
                    val name = t["name"]!!.jsonPrimitive.content
                    val fields = t["fields"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content }
                    val at = tables.indexOfFirst { it.table == name }
                    if (at < 0) {
                        tables.add(FakeTable(name, fields, (t["external_key"] as? JsonArray)?.map { it.jsonPrimitive.content }))
                    } else {
                        tables[at] = tables[at].copy(fields = fields)
                    }
                }
                return SlotState(s.sv + 1, tables)
            }
            var now: SlotState = current
            if (raced) {
                raced = false
                now = grow(now)
                slot = now
            }
            if (document["base_version"]!!.jsonPrimitive.content != now.sv.toString()) {
                return reply(
                    409,
                    """{"error":{"code":"draft_outdated","reason":"base_version","current_sv":${now.sv},"message":"outdated"}}""",
                )
            }
            val target = now.sv + 1
            if (growOutcome == "applied") slot = grow(now)
            val sv = if (growOutcome == "applied") ""","sv":$target""" else ""
            return reply(
                200,
                """{"draft":"dr_2","slot":"mail","slot_id":"sl_mail","target_sv":$target,"outcome":"$growOutcome"$sv}""",
            )
        }
        if (path == "/v1/drafts") {
            val document = req.body!!.jsonObject["document"]!!.jsonObject
            val listed = document["tables"]!!.jsonArray.map { it.jsonObject }
            for ((i, t) in listed.withIndex()) {
                if ("aliases" in t) return later("tables/$i/aliases")
            }
            if (draftOutcome == "applied") {
                slot =
                    SlotState(
                        sv = 1,
                        tables =
                            listed.map { t ->
                                FakeTable(
                                    t["name"]!!.jsonPrimitive.content,
                                    t["fields"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content },
                                    (t["external_key"] as? JsonArray)?.map { it.jsonPrimitive.content },
                                )
                            },
                    )
            }
            val sv = if (draftOutcome == "applied") ""","sv":1""" else ""
            return reply(200, """{"draft":"dr_1","slot":"mail","slot_id":"sl_mail","target_sv":1,"outcome":"$draftOutcome"$sv}""")
        }
        if (path == "/v1/writes") {
            val key = req.headers["idempotency-key"] ?: ""
            val done = keys[key]
            if (done != null && done.first != req.raw) {
                return reply(
                    400,
                    """{"error":{"code":"invalid_argument","reason":"idempotency_key_reuse","message":"the idempotency key was used with another request"}}""",
                )
            }
            if (done != null) return reply(200, done.second.dropLast(1) + ""","replayed":true}""")
            val sent = req.body!!.jsonObject["ops"]!!.jsonArray.map { it.jsonObject }
            if (refuseRevokeOp != null && refuseRevokeOp < sent.size && sent[refuseRevokeOp]["intent"] == JsonPrimitive("revoke")) {
                return reply(
                    400,
                    """{"error":{"code":"invalid_argument","reason":"malformed","param":"ops/$refuseRevokeOp/external_key","message":"malformed"}}""",
                )
            }
            for ((i, op) in sent.withIndex()) {
                val field = (op["set"] as? JsonObject)?.entries?.find { invalid != null && it.value == invalid }?.key ?: continue
                return reply(
                    422,
                    """{"error":{"code":"validation_failed","message":"a value is not valid","details":[{"op":$i,"table":${op["table"]},"field":"$field","code":"type_mismatch"}]}}""",
                )
            }
            val keyed = sent.filter { "external_key" in it }
            val summary = linkedMapOf("created" to 0, "updated" to 0, "unchanged" to 0, "pending" to 0, "skipped" to 0)
            if (keyed.any { it["intent"] == JsonPrimitive("revoke") }) summary["revoked"] = 0
            val outcomes =
                keyed.map { op ->
                    val at = JsonArray(listOf(op["table"]!!, op["external_key"]!!))
                    if (op["intent"] == JsonPrimitive("revoke")) {
                        // A revoke takes away the row its key found; a key with no row is absent.
                        if (at in delivered) {
                            delivered.remove(at)
                            summary["revoked"] = summary.getValue("revoked") + 1
                            return@map """{"outcome":"revoked"}"""
                        }
                        return@map """{"outcome":"absent"}"""
                    }
                    val outcome =
                        byKey[op["external_key"]!!]
                            ?: when {
                                at !in delivered -> "created"
                                delivered[at] == op["set"] -> "unchanged"
                                else -> "updated"
                            }
                    if (outcome != "skipped" && outcome != "pending") delivered[at] = op["set"]
                    summary[outcome] = summary.getValue(outcome) + 1
                    """{"outcome":"$outcome"}"""
                }
            val status = if (summary.getValue("pending") > 0) "pending" else "saved"
            val pending = (0 until summary.getValue("pending")).joinToString(",") { """{"item":"it_$it"}""" }
            val ops = if (keyed.isEmpty()) "" else outcomes.joinToString(",")
            val counted =
                if (keyed.isEmpty()) {
                    ""
                } else {
                    ""","external_key_summary":{${summary.entries.joinToString(",") { "\"${it.key}\":${it.value}" }}}"""
                }
            val receipt = """{"status":"$status","sv":${current?.sv},"ops":[$ops],"pending":[$pending]$counted}"""
            keys[key] = (req.raw ?: "") to receipt
            return reply(200, receipt)
        }
        return reply(404, """{"error":{"code":"not_found","message":"no such thing"}}""")
    }
}

private fun base(
    service: FakeService? = null,
    provider: ConnectorProvider = MailProvider(),
): ConnectorClientBuilder =
    ConnectorClient
        .builder()
        .setManifest(MANIFEST)
        .setCredential("sk_conn_fictional")
        .setBaseUrl("https://saveslot.example.com")
        .setProvider(provider)
        .setSleep {}
        .apply { service?.let { setHttpClient(it.http) } }

private fun caught(f: suspend () -> Unit): SaveslotException? =
    try {
        runBlocking { f() }
        null
    } catch (e: SaveslotException) {
        e
    }

private fun json(text: String) = Json.parseToJsonElement(text)

class ConnectorClientTest {
    @Before
    fun reset() = ConnectorClient.reset()

    // builder

    @Test
    fun `builds and keeps a copy of the manifest`() {
        val sdk = base().build()
        assertEquals(MANIFEST, sdk.manifest)
        assertFalse(sdk.initialized)
    }

    @Test
    fun `refuses to build without a valid setting, naming it`() {
        val cases: List<Pair<String, () -> ConnectorClientBuilder>> =
            listOf(
                "manifest" to { ConnectorClient.builder().setCredential("c").setBaseUrl("https://x") },
                "credential" to { base().setCredential("") },
                "baseUrl" to { base().setBaseUrl("") },
                "provider" to { ConnectorClient.builder().setManifest(MANIFEST).setCredential("c").setBaseUrl("https://x") },
                "manifest.name" to { base().setManifest(MANIFEST.copy(name = " ")) },
                "manifest.platforms" to { base().setManifest(MANIFEST.copy(platforms = emptyList())) },
                "manifest.platforms" to {
                    base().setManifest(MANIFEST.copy(platforms = listOf(ConnectorPlatform.IOS, ConnectorPlatform.IOS)))
                },
                "manifest.packages.android" to {
                    base().setManifest(
                        MANIFEST.copy(
                            platforms = listOf(ConnectorPlatform.IOS, ConnectorPlatform.ANDROID),
                            packages = mapOf(ConnectorPlatform.IOS to "https://apps.apple.com/app/id000"),
                        ),
                    )
                },
                "manifest.packages.flutter" to {
                    base().setManifest(MANIFEST.copy(packages = mapOf(ConnectorPlatform.FLUTTER to "com.example.mail")))
                },
                "headers.Authorization" to { base().setHeaders(mapOf("Authorization" to "Bearer other")) },
                "headers.idempotency-key" to { base().setHeaders(mapOf("idempotency-key" to "k")) },
                "retries" to { base().setRetries(ConnectorClient.MAX_RETRIES + 1) },
                "retries" to { base().setRetries(-1) },
                "timeout" to { base().setTimeout(0) },
            )
        for ((field, make) in cases) {
            ConnectorClient.reset()
            val error = caught { make().build() }
            assertEquals(field, "invalid_config", error?.code)
            assertEquals(field, mapOf("field" to field), error?.details)
        }
    }

    @Test
    fun `keeps a package address for each mobile platform`() {
        val sdk =
            base()
                .setManifest(
                    MANIFEST.copy(
                        platforms = listOf(ConnectorPlatform.IOS, ConnectorPlatform.ANDROID),
                        packages =
                            mapOf(
                                ConnectorPlatform.IOS to "https://apps.apple.com/app/id000",
                                ConnectorPlatform.ANDROID to "com.example.mail",
                            ),
                    ),
                ).build()
        assertEquals(listOf(ConnectorPlatform.IOS, ConnectorPlatform.ANDROID), sdk.manifest.platforms)
        assertEquals(
            mapOf(ConnectorPlatform.IOS to "https://apps.apple.com/app/id000", ConnectorPlatform.ANDROID to "com.example.mail"),
            sdk.manifest.packages,
        )
    }

    @Test
    fun `has the platforms the service knows, in a fixed order`() {
        assertEquals(listOf("cloud", "ios", "android", "flutter", "react_native"), ConnectorPlatform.entries.map { it.value })
    }

    @Test
    fun `builds one instance, reached from anywhere with with()`() {
        assertEquals("not_built", caught { ConnectorClient.with() }?.code)
        val sdk = base().build()
        assertSame(sdk, ConnectorClient.with())
        assertEquals("already_built", caught { base().build() }?.code)
        ConnectorClient.reset()
        assertNotSame(sdk, base().build())
    }

    @Test
    fun `refuses a credential a token cannot be, without quoting it`() {
        for (credential in listOf("slt_secret\nline2", "slt_secret ", "slt_秘密")) {
            ConnectorClient.reset()
            val error = caught { base().setCredential(credential).build() }
            assertEquals("invalid_config", error?.code)
            assertEquals(mapOf("field" to "credential"), error?.details)
            assertFalse(error?.message.orEmpty().contains("secret"))
            assertEquals(null, error?.cause)
        }
    }

    @Test
    fun `sends the credential, the SDK and connector in User-Agent, and the extra headers`() {
        val service = FakeService(mailState())
        val sdk =
            base(service)
                .setManifest(MANIFEST.copy(id = "com.example.邮件"))
                .setHeaders(mapOf("X-Trace-Id" to "trace-1"))
                .build()
        runBlocking { sdk.init() }
        val headers = service.seen[0].headers
        assertEquals("Bearer sk_conn_fictional", headers["authorization"])
        assertEquals("saveslot-connector-android/${ConnectorClient.SDK_VERSION} (com.example.邮件/1.2.0)", headers["user-agent"])
        assertEquals("trace-1", headers["x-trace-id"])
        assertEquals("application/json", headers["accept"])
    }

    // init

    @Test
    fun `creates the slot with every declared table when it does not exist`() {
        val service = FakeService(null)
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        assertTrue(sdk.initialized)
        val drafts = service.posts()
        assertEquals(1, drafts.size)
        val document = drafts[0].body!!.jsonObject["document"]!!.jsonObject
        assertEquals(JsonPrimitive("mail"), document["slot"])
        assertEquals(JsonNull, document["base_version"])
        assertEquals(JsonPrimitive("Asia/Shanghai"), document["timezone"])
        assertEquals(listOf("messages", "notes"), document["tables"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content })
        assertEquals("com.example.mail", drafts[0].headers["x-task-id"])
    }

    @Test
    fun `writes the schema document as connector-ts does`() {
        val service = FakeService(null)
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        val document = service.posts()[0].body!!.jsonObject["document"]
        val expected =
            json(
                """
                {"slot":"mail","base_version":null,"timezone":"Asia/Shanghai","tables":[
                  {"name":"messages","kind":"base","description":"One message received",
                   "time":{"type":"event","field":"received_at"},
                   "fields":[
                     {"name":"message_id","type":"text","description":"The Message-ID","required":true},
                     {"name":"received_at","type":"zoned_datetime","description":"When received","required":true},
                     {"name":"subject","type":"text","description":"The subject"}]},
                  {"name":"notes","kind":"base","description":"A note about the mailbox","time":{"type":"none"},
                   "fields":[{"name":"text","type":"text","description":"The note"}]}]}
                """,
            )
        assertEquals(expected, document)
    }

    @Test
    fun `sends each table's and field's labels with the draft, the common fields' included`() {
        val service = FakeService(null)
        val labelled =
            MESSAGES.copy(
                labels = mapOf("en" to "Messages", "zh-CN" to "邮件"),
                fields = MESSAGES.fields + CommonFields.sourceApp,
            )
        runBlocking { base(service, MailProvider(listOf(labelled))).build().init() }
        val drafts = service.posts()
        assertEquals(1, drafts.size)
        val table = drafts[0].body!!.jsonObject["document"]!!.jsonObject["tables"]!!.jsonArray[0].jsonObject
        assertEquals(json("""{"en":"Messages","zh-CN":"邮件"}"""), table["labels"])
        assertEquals(
            json(
                """{"name":"source_app","type":"text","description":"The app that wrote it",
                   "labels":{"en":"App","zh-CN":"来源应用","zh-TW":"來源應用程式"}}""",
            ),
            table["fields"]!!.jsonArray.last(),
        )
    }

    @Test
    fun `sends the draft again without any labels when the service refuses the key`() {
        val service = FakeService(null, refuseLabels = true)
        val labelled =
            MESSAGES.copy(
                labels = mapOf("en" to "Messages", "zh-CN" to "邮件"),
                fields = MESSAGES.fields + CommonFields.device,
            )
        val sdk = base(service, MailProvider(listOf(labelled, NOTES))).build()
        runBlocking { sdk.init() }
        assertTrue(sdk.initialized)
        // Refused once for the labels, then made without them.
        val drafts = service.posts()
        assertEquals(2, drafts.size)
        assertTrue(drafts[0].raw!!.contains("\"labels\""))
        assertFalse(drafts[1].raw!!.contains("\"labels\""))
        assertEquals(
            listOf("message_id", "received_at", "subject", "device"),
            drafts[1].body!!.jsonObject["document"]!!.jsonObject["tables"]!!.jsonArray[0].jsonObject["fields"]!!.jsonArray.map {
                it.jsonObject["name"]!!.jsonPrimitive.content
            },
        )
    }

    @Test
    fun `creates nothing when the slot has every table, even when init is called at once twice`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking {
            listOf(async { sdk.init() }, async { sdk.init() }).awaitAll()
            sdk.init()
        }
        assertEquals(0, service.posts().size)
        assertEquals(1, service.seen.count { it.path == "/v1/slots/mail/tables?tables=messages%2Cnotes" })
    }

    @Test
    fun `adds a missing table and missing optional fields in one draft on the slot's version`() {
        val service = FakeService(mailState().copy(tables = listOf(FakeTable("messages", listOf("message_id", "received_at")))))
        val sdk = base(service).build()
        assertEquals(InitResult(pending = null), runBlocking { sdk.init() })
        assertTrue(sdk.initialized)
        val drafts = service.posts()
        assertEquals(1, drafts.size)
        // The slot's document as the service gave it, listing only what changes: the table it has with
        // its fields and IDs as they are and the new one after them, and the new table.
        val expected =
            json(
                """
                {"slot":"mail","base_version":3,"timezone":"Asia/Shanghai","tables":[
                  {"name":"messages","id":"t_messages","kind":"base","fields":[
                     {"name":"message_id","id":"f_message_id","type":"text"},
                     {"name":"received_at","id":"f_received_at","type":"text"},
                     {"name":"subject","type":"text","description":"The subject"}]},
                  {"name":"notes","kind":"base","description":"A note about the mailbox","time":{"type":"none"},
                   "fields":[{"name":"text","type":"text","description":"The note"}]}]}
                """,
            )
        assertEquals(expected, drafts[0].body!!.jsonObject["document"])
        // Written to at the new version.
        runBlocking { sdk.write(listOf(Note("hello"), MailMessage("m1", "Hi"))) }
        assertEquals(listOf(JsonPrimitive(4), JsonPrimitive(4)), service.posts().drop(1).map { it.body!!.jsonObject["sv"] })
    }

    @Test
    fun `reports a missing required field and changes nothing`() {
        val service = FakeService(mailState().copy(tables = listOf(FakeTable("messages", listOf("message_id", "subject")))))
        val sdk = base(service).build()
        val error = caught { sdk.init() }
        assertEquals("schema_mismatch", error?.code)
        assertEquals(
            mapOf("tables" to listOf(mapOf("table" to "messages", "missingFields" to listOf("received_at"), "required" to true))),
            error?.details,
        )
        assertFalse(error?.message.orEmpty().contains("updateTable"))
        assertFalse(sdk.initialized)
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `drafts again on the slot as it is when another draft changed it first, and adds nothing twice`() {
        val service =
            FakeService(
                mailState().copy(tables = listOf(FakeTable("messages", listOf("message_id", "received_at", "subject")))),
                raced = true,
            )
        val sdk = base(service).build()
        assertEquals(InitResult(pending = null), runBlocking { sdk.init() })
        // The first draft was outdated; read again, the slot had the table: nothing more sent.
        assertEquals(1, service.posts().size)
        runBlocking { sdk.write(listOf(Note("hello"))) }
        assertEquals(JsonPrimitive(4), service.posts()[1].body!!.jsonObject["sv"])
    }

    @Test
    fun `gives up after drafts outdated again and again`() {
        val service =
            FakeService(
                mailState().copy(tables = listOf(FakeTable("messages", listOf("message_id", "received_at", "subject")))),
                outdated = true,
            )
        val sdk = base(service).build()
        val error = caught { sdk.init() }
        assertEquals("draft_outdated", error?.code)
        assertEquals(409, error?.status)
        assertEquals(3, service.posts().count { it.path == "/v1/drafts" })
        assertFalse(sdk.initialized)
    }

    @Test
    fun `when adding waits for the user - writes the other tables, not those, and does not send it again`() {
        val service =
            FakeService(
                mailState().copy(
                    tables =
                        listOf(
                            FakeTable("messages", listOf("message_id", "received_at")),
                            FakeTable("notes", listOf("text")),
                        ),
                ),
                growOutcome = "pending",
            )
        val sdk = base(service).build()
        val waiting = PendingDraft(draft = "dr_2", tables = listOf("messages"))
        assertEquals(InitResult(waiting), runBlocking { sdk.init() })
        assertTrue(sdk.initialized)
        assertEquals(waiting, sdk.pending)
        val error = caught { sdk.write(listOf(MailMessage("m1", "Hi"))) }
        assertEquals("schema_pending", error?.code)
        assertEquals(mapOf("draft" to "dr_2", "table" to "messages"), error?.details)
        runBlocking { sdk.write(listOf(Note("hello"))) }
        // Asked again: still waiting, and the draft is not sent again (it would replace the one the
        // user is asked about).
        assertEquals(InitResult(waiting), runBlocking { sdk.init() })
        assertEquals(1, service.posts().count { it.path == "/v1/drafts" })
        // The user confirmed it.
        service.slot =
            SlotState(
                sv = 4,
                tables =
                    listOf(
                        FakeTable("messages", listOf("message_id", "received_at", "subject")),
                        FakeTable("notes", listOf("text")),
                    ),
            )
        assertEquals(InitResult(pending = null), runBlocking { sdk.init() })
        assertEquals(null, sdk.pending)
        runBlocking { sdk.write(listOf(MailMessage("m1", "Hi"))) }
    }

    @Test
    fun `stops when creating waits for the user's confirmation`() {
        val sdk = base(FakeService(null, draftOutcome = "pending")).build()
        val error = caught { sdk.init() }
        assertEquals("schema_pending", error?.code)
        assertEquals(mapOf("draft" to "dr_1"), error?.details)
        assertFalse(sdk.initialized)
    }

    @Test
    fun `stays uninitialized when the credential is refused, and can try again`() {
        val sdk = base(FakeService(mailState(), statuses = listOf(401))).build()
        val error = caught { sdk.init() }
        assertEquals("unauthenticated", error?.code)
        assertEquals(401, error?.status)
        assertFalse(sdk.initialized)
        runBlocking { sdk.init() }
        assertTrue(sdk.initialized)
    }

    @Test
    fun `refuses an unusable schema, sending no draft`() {
        val cases =
            listOf<(SchemaBuilder) -> SchemaBuilder>(
                { it.addTable(MESSAGES) },
                { it.addSlot("mail", "UTC") },
                { it.addSlot("mail", "UTC").addSlot("other", "UTC") },
                { it.addSlot("mail", "UTC").addTable(MESSAGES).addTable(MESSAGES.copy(name = "Messages")) },
                // A label under something that is not a language tag.
                { it.addSlot("mail", "UTC").addTable(MESSAGES.copy(labels = mapOf("en US" to "Messages"))) },
                // An empty label of a field.
                {
                    it.addSlot("mail", "UTC").addTable(MESSAGES.copy(fields = listOf(CommonFields.device.copy(labels = mapOf("en" to " ")))))
                },
            )
        for (define in cases) {
            ConnectorClient.reset()
            val service = FakeService(null)
            assertEquals("invalid_schema", caught { base(service, SchemaOf(define)).build().init() }?.code)
            assertEquals(0, service.posts().size)
        }
    }

    // write

    @Test
    fun `refuses before init`() {
        val sdk = base(FakeService(mailState())).build()
        assertEquals("not_initialized", caught { sdk.write(listOf(Note("hi"))) }?.code)
    }

    @Test
    fun `writes records by table, as inserts, with the slot's version and the manifest id as task`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        val result =
            runBlocking {
                sdk.init()
                sdk.write(listOf(MailMessage("m1", "Hello"), Note("checked"), MailMessage("m1", "Hello again")))
            }
        val (messages, notes) = service.posts()
        val ops =
            listOf("Hello", "Hello again").joinToString(",") {
                """{"intent":"insert","table":"mail.messages","set":{"message_id":"m1","received_at":"2026-11-18T09:00:00+08:00[Asia/Shanghai]","subject":"$it"}}"""
            }
        assertEquals(json("""{"sv":3,"ops":[$ops]}"""), messages.body)
        assertEquals(json("""{"sv":3,"ops":[{"intent":"insert","table":"mail.notes","set":{"text":"checked"}}]}"""), notes.body)
        assertEquals("com.example.mail", messages.headers["x-task-id"])
        assertEquals(WriteResult(records = 3, created = 3), result)
    }

    @Test
    fun `splits large writes, each under its own key derived from the given one`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking {
            sdk.init()
            sdk.write((0 until 250).map { Note("note $it") }, key = "sync-7", task = "整理账单")
        }
        assertEquals(listOf("sync-7.notes.0", "sync-7.notes.1", "sync-7.notes.2"), service.posts().map { it.headers["idempotency-key"] })
        assertEquals(listOf(100, 100, 50), service.posts().map { (it.body!!.jsonObject["ops"] as JsonArray).size })
        assertEquals("整理账单", service.posts()[0].headers["x-task-id"])
    }

    @Test
    fun `counts a write sent again under the same key as replayed, not created`() {
        val sdk = base(FakeService(mailState())).build()
        val notes = (0 until 150).map { Note("note $it") }
        runBlocking {
            sdk.init()
            assertEquals(WriteResult(records = 150, created = 150), sdk.write(notes, key = "k"))
            assertEquals(WriteResult(records = 150, replayed = 150), sdk.write(notes, key = "k"))
        }
    }

    @Test
    fun `refuses a table not declared, a bad task, and a key too long for a later part, sending nothing`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        val lap =
            object : SlotRecord() {
                override fun table() = "laps"

                override fun fields() = emptyMap<String, Any?>()
            }
        assertEquals("unknown_table", caught { sdk.write(listOf(lap)) }?.code)
        assertEquals("invalid_argument", caught { sdk.write(listOf(Note("x")), task = " padded ") }?.code)
        // `<key>.notes.0` is 256 characters, `<key>.notes.10` is 257.
        val notes = (0 until 1100).map { Note("note $it") }
        assertEquals("invalid_argument", caught { sdk.write(notes, key = "k".repeat(248)) }?.code)
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `refuses a record JSON cannot carry before sending anything, naming it`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        val cycle = mutableMapOf<String, Any?>()
        cycle["self"] = cycle
        for (bad in listOf(mapOf("count" to java.math.BigInteger.TEN), mapOf("cycle" to cycle), mapOf("when" to Any()))) {
            val error = caught { sdk.write(listOf(Note("fine"), Note("bad", bad)), key = "k") }
            assertEquals("invalid_argument", error?.code)
            assertEquals(null, error?.status)
            assertEquals(mapOf("table" to "notes", "record" to 1), error?.details)
        }
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `refuses a record holding NaN or an infinity before sending anything, naming it`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        val values: List<Any> =
            listOf(Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY, Float.NaN, Float.POSITIVE_INFINITY)
        for (value in values) {
            for (bad in listOf(mapOf("n" to value), mapOf("l" to listOf(1, value)), mapOf("m" to mapOf("value" to value)))) {
                val error = caught { sdk.write(listOf(Note("fine"), Note("bad", bad)), key = "k") }
                assertEquals("invalid_argument", error?.code)
                assertEquals(null, error?.status)
                assertEquals(mapOf("table" to "notes", "record" to 1), error?.details)
            }
        }
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `tells other records under a key already used apart, with what had been applied`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        val first = (0 until 150).map { Note("note $it") }
        runBlocking {
            sdk.init()
            sdk.write(first, key = "P")
        }
        val more = first + (0 until 10).map { Note("new $it") }
        val error = caught { sdk.write(more, key = "P") }
        assertEquals("key_reused", error?.code)
        assertEquals(400, error?.status)
        assertEquals(WriteResult(records = 160, created = 0, replayed = 100, pending = 0), error?.written)
        assertTrue(error?.message.orEmpty().contains("write 2 of 2"))
        assertEquals(4, service.posts().size)
    }

    @Test
    fun `gives what had been applied with any error once sending has started`() {
        val sdk = base(FakeService(mailState(), statuses = listOf(200, 200, 200, 200, 401))).build()
        runBlocking { sdk.init() }
        val error = caught { sdk.write((0 until 150).map { Note("note $it") }) }
        assertEquals("unauthenticated", error?.code)
        assertEquals(401, error?.status)
        assertEquals(WriteResult(records = 150, created = 100, replayed = 0, pending = 0), error?.written)
    }

    @Test
    fun `keeps a record's field order and sends numbers, booleans, null, lists and maps`() {
        val service = FakeService(mailState())
        val sdk = base(service).build()
        runBlocking {
            sdk.init()
            sdk.write(listOf(Note("x", linkedMapOf("n" to 5, "d" to 1.5, "b" to true, "z" to null, "l" to listOf(1, "a"), "m" to mapOf("k" to "v")))))
        }
        val set = (service.posts()[0].body!!.jsonObject["ops"] as JsonArray)[0].jsonObject["set"] as JsonObject
        assertEquals(json("""{"text":"x","n":5,"d":1.5,"b":true,"z":null,"l":[1,"a"],"m":{"k":"v"}}"""), set)
        assertEquals(listOf("text", "n", "d", "b", "z", "l", "m"), set.keys.toList())
    }

    // writes by source key

    @Test
    fun `declares the key in the draft that creates the slot`() {
        val service = FakeService(null)
        runBlocking { base(service, MailProvider(listOf(RIDES))).build().init() }
        val tables = service.posts()[0].body!!.jsonObject["document"]!!.jsonObject["tables"]!!.jsonArray
        assertEquals(json("""["origin","ride_id"]"""), tables[0].jsonObject["external_key"])
    }

    @Test
    fun `writes each record by its key, as update, the key fields out of set`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            sdk.write(listOf(Ride("r-1", 12), Note("synced")))
        }
        val (rides, notes) = service.posts()
        assertEquals(
            json(
                """{"sv":2,"ops":[{"intent":"update","table":"mail.rides",
                   "external_key":{"origin":"app","ride_id":"r-1"},"set":{"fare":12}}]}""",
            ),
            rides.body,
        )
        // A table without a key is written as before.
        val op = notes.body!!.jsonObject["ops"]!!.jsonArray[0].jsonObject
        assertEquals(JsonPrimitive("insert"), op["intent"])
        assertEquals(JsonPrimitive("mail.notes"), op["table"])
    }

    @Test
    fun `counts each record by how it ended - created, unchanged, updated, awaiting, skipped`() {
        fun id(ride: String) = json("""{"origin":"app","ride_id":"$ride"}""")
        val service = FakeService(ridesState(), byKey = mapOf(id("r-4") to "pending", id("r-5") to "skipped"))
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            val first = sdk.write(listOf(Ride("r-1", 10), Ride("r-2", 20), Ride("r-3", 30)))
            assertEquals(WriteResult(records = 3, created = 3), first)
            val again =
                sdk.write(
                    listOf(Ride("r-1", 10), Ride("r-2", 21), Ride("r-3", 30), Ride("r-4", 40), Ride("r-5", 50), Note("not keyed")),
                )
            assertEquals(
                WriteResult(records = 6, created = 1, updated = 1, unchanged = 2, awaiting = 1, skipped = 1, pending = 1),
                again,
            )
        }
    }

    @Test
    fun `refuses a record without a key field, or with it null, sending nothing`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val noId =
            object : SlotRecord() {
                override fun table() = "rides"

                override fun fields() = mapOf("origin" to "app", "fare" to 1)
            }
        val missing = caught { sdk.write(listOf(Ride("r-1", 1), noId)) }
        assertEquals("invalid_argument", missing?.code)
        assertEquals(mapOf("table" to "rides", "record" to 1, "field" to "ride_id"), missing?.details)
        val nulled = caught { sdk.write(listOf(Ride("r-1", 1, mapOf("origin" to null)))) }
        assertEquals("invalid_argument", nulled?.code)
        assertEquals(mapOf("table" to "rides", "record" to 0, "field" to "origin"), nulled?.details)
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `refuses two records with the same key in one call, even in different parts, sending nothing`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val rides = (0 until 150).map { Ride("r-$it", it) }.toMutableList()
        // The same key in another normalization form: the service compares text after NFC.
        rides.add(Ride("caf\u00e9", 1))
        rides.add(Ride("cafe\u0301", 2))
        val error = caught { sdk.write(rides) }
        assertEquals("invalid_argument", error?.code)
        assertEquals(mapOf("table" to "rides", "records" to listOf(150, 151)), error?.details)
        val twice = caught { sdk.write(listOf(Ride("r-1", 1), Ride("r-1", 2))) }
        assertEquals(listOf(0, 1), twice?.details?.get("records"))
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `refuses a record with only its key fields, naming it, sending nothing`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }

        class KeyOnly(
            extra: Map<String, Any?> = emptyMap(),
        ) : SlotRecord() {
            private val fields = linkedMapOf<String, Any?>("origin" to "app", "ride_id" to "r-9").apply { putAll(extra) }

            override fun table() = "rides"

            override fun fields() = fields
        }
        val error = caught { sdk.write(listOf(Ride("r-1", 1), Note("n"), KeyOnly())) }
        assertEquals("invalid_argument", error?.code)
        assertEquals(null, error?.status)
        assertEquals(mapOf("table" to "rides", "record" to 2), error?.details)
        assertEquals(
            "record 2 (table rides) has only its source key fields: give at least one other field to write",
            error?.message,
        )
        assertEquals(0, service.posts().size)
        // A field set to null is a value to write.
        assertEquals(WriteResult(records = 1, created = 1), runBlocking { sdk.write(listOf(KeyOnly(mapOf("fare" to null)))) })
    }

    @Test
    fun `names the caller's record when the service refuses an op of a later part`() {
        val service = FakeService(ridesState(), invalid = JsonPrimitive(-1))
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        // Notes between the rides: a ride's index in the call is not its index in its part.
        val records = mutableListOf<SlotRecord>()
        for (i in 0 until 150) records.addAll(listOf(Ride("r-$i", i), Note("note $i")))
        // Ride 130 is op 30 of the second part of rides, and record 260 of the call.
        records[260] = Ride("r-130", -1)
        val error = caught { sdk.write(records) }
        assertEquals("validation_failed", error?.code)
        assertEquals(422, error?.status)
        assertEquals(listOf(260), error?.records)
        assertEquals(
            listOf(mapOf("op" to 30L, "table" to "mail.rides", "field" to "fare", "code" to "type_mismatch")),
            error?.details?.get("details"),
        )
        assertEquals(WriteResult(records = 300, created = 100), error?.written)
        assertTrue(error?.message.orEmpty().contains("write 2 of 4; record 260"))
        assertEquals(2, service.posts().size)
    }

    @Test
    fun `refuses at init a slot whose table has another key, or a key when none is declared`() {
        val other = ridesState().let { s -> s.copy(tables = listOf(s.tables[0].copy(externalKey = listOf("ride_id")), s.tables[1])) }
        val a = caught { base(FakeService(other), MailProvider(listOf(RIDES, NOTES))).build().init() }
        assertEquals("schema_mismatch", a?.code)
        assertEquals(
            mapOf(
                "tables" to
                    listOf(
                        mapOf(
                            "table" to "rides",
                            "externalKey" to mapOf("declared" to listOf("origin", "ride_id"), "slot" to listOf("ride_id")),
                        ),
                    ),
            ),
            a?.details,
        )
        ConnectorClient.reset()
        val b = caught { base(FakeService(ridesState()), MailProvider(listOf(RIDES.copy(externalKey = null), NOTES))).build().init() }
        assertEquals(
            mapOf(
                "tables" to
                    listOf(
                        mapOf("table" to "rides", "externalKey" to mapOf("declared" to null, "slot" to listOf("origin", "ride_id"))),
                    ),
            ),
            b?.details,
        )
        // The same fields in another order are the same key.
        ConnectorClient.reset()
        val c = base(FakeService(ridesState()), MailProvider(listOf(RIDES.copy(externalKey = listOf("ride_id", "origin")), NOTES))).build()
        assertEquals(InitResult(pending = null), runBlocking { c.init() })
        assertTrue(c.initialized)
    }

    // revokes by source key

    @Test
    fun `revokes by source key, grouped by table, at most 100 to a write, with the slot's version`() {
        val keyedNotes =
            TableDefinition(
                name = "notes",
                description = "Notes keyed by their text",
                time = TableTime.None,
                fields = listOf(FieldDefinition("text", FieldType.TEXT, "The note")),
                externalKey = listOf("text"),
            )
        val state =
            ridesState().let { s -> s.copy(tables = listOf(s.tables[0], FakeTable("notes", listOf("text"), listOf("text")))) }
        val service = FakeService(state)
        val sdk = base(service, MailProvider(listOf(RIDES, keyedNotes))).build()
        runBlocking {
            sdk.init()
            // Other fields are ignored; the key fields go in the key's order.
            val rides = (0 until 150).map { Ride("r-$it", it, mapOf("note" to "ignored")) }
            sdk.revoke(rides + listOf(Note("old", mapOf("extra" to 1))), key = "del-1", task = "清理")
        }
        val posts = service.posts()
        assertEquals(
            listOf("del-1.revoke.rides.0", "del-1.revoke.rides.1", "del-1.revoke.notes.0"),
            posts.map { it.headers["idempotency-key"] },
        )
        assertEquals(listOf(100, 50, 1), posts.map { (it.body!!.jsonObject["ops"] as JsonArray).size })
        assertEquals(listOf("清理", "清理", "清理"), posts.map { it.headers["x-task-id"] })
        val first = posts[0].body!!.jsonObject
        assertEquals(JsonPrimitive(2), first["sv"])
        assertEquals(
            json("""{"intent":"revoke","table":"mail.rides","external_key":{"origin":"app","ride_id":"r-0"}}"""),
            first["ops"]!!.jsonArray[0],
        )
        assertEquals(
            json("""{"sv":2,"ops":[{"intent":"revoke","table":"mail.notes","external_key":{"text":"old"}}]}"""),
            posts[2].body,
        )
    }

    @Test
    fun `revoke without a key sends a new idempotency key each call, and the manifest id as task`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            sdk.revoke(listOf(Ride("r-1", 1)))
            sdk.revoke(listOf(Ride("r-1", 1)))
        }
        val (a, b) = service.posts()
        assertFalse(a.headers["idempotency-key"] == b.headers["idempotency-key"])
        assertEquals("com.example.mail", a.headers["x-task-id"])
    }

    @Test
    fun `counts each revoke once - revoked, absent, or replayed`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            sdk.write(listOf(Ride("r-1", 10), Ride("r-2", 20)))
            val gone = listOf(Ride("r-1", 0), Ride("r-2", 0), Ride("r-3", 0))
            assertEquals(RevokeResult(records = 3, revoked = 2, absent = 1), sdk.revoke(gone, key = "d"))
            assertEquals(RevokeResult(records = 3, replayed = 3), sdk.revoke(gone, key = "d"))
            // Already revoked: absent.
            assertEquals(RevokeResult(records = 1, absent = 1), sdk.revoke(listOf(Ride("r-1", 0))))
            // Replayed parts count all their ops, the others as the service answered.
            val many = (0 until 150).map { Ride("x-$it", 0) }
            sdk.revoke(many.take(100), key = "m")
            assertEquals(RevokeResult(records = 150, absent = 50, replayed = 100), sdk.revoke(many, key = "m"))
        }
    }

    @Test
    fun `counts a receipt without revoked as all absent`() {
        val service =
            FakeService(
                ridesState(),
                changes =
                    mapOf(
                        "/v1/writes" to { b ->
                            val summary = b["external_key_summary"]?.jsonObject
                            if (summary == null) b else JsonObject(b + ("external_key_summary" to JsonObject(summary - "revoked")))
                        },
                    ),
            )
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            sdk.write(listOf(Ride("r-1", 10)))
            assertEquals(RevokeResult(records = 1, absent = 1), sdk.revoke(listOf(Ride("r-1", 0))))
        }
    }

    @Test
    fun `revoke refuses before init, a table not declared, and a table without a source key, sending nothing`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        assertEquals("not_initialized", caught { sdk.revoke(listOf(Ride("r-1", 1))) }?.code)
        runBlocking { sdk.init() }
        val lap =
            object : SlotRecord() {
                override fun table() = "laps"

                override fun fields() = emptyMap<String, Any?>()
            }
        assertEquals("unknown_table", caught { sdk.revoke(listOf(Ride("r-1", 1), lap)) }?.code)
        val unkeyed = caught { sdk.revoke(listOf(Ride("r-1", 1), Note("hi"))) }
        assertEquals("invalid_argument", unkeyed?.code)
        assertEquals(mapOf("table" to "notes", "record" to 1), unkeyed?.details)
        assertEquals("invalid_argument", caught { sdk.revoke(listOf(Ride("r-1", 1)), task = " padded ") }?.code)
        // `<key>.revoke.rides.0` is 257 characters.
        assertEquals("invalid_argument", caught { sdk.revoke(listOf(Ride("r-1", 1)), key = "k".repeat(242)) }?.code)
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `revoke refuses a record without a key field, or with it null, sending nothing`() {
        val service = FakeService(ridesState())
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val noId =
            object : SlotRecord() {
                override fun table() = "rides"

                override fun fields() = mapOf("origin" to "app")
            }
        val missing = caught { sdk.revoke(listOf(Ride("r-1", 1), noId)) }
        assertEquals("invalid_argument", missing?.code)
        assertEquals(mapOf("table" to "rides", "record" to 1, "field" to "ride_id"), missing?.details)
        val nulled = caught { sdk.revoke(listOf(Ride("r-1", 1, mapOf("origin" to null)))) }
        assertEquals("invalid_argument", nulled?.code)
        assertEquals(mapOf("table" to "rides", "record" to 0, "field" to "origin"), nulled?.details)
        assertEquals(0, service.posts().size)
    }

    @Test
    fun `revoke names the caller's record when the service refuses an op of a later part`() {
        val service = FakeService(ridesState(), refuseRevokeOp = 10)
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val error = caught { sdk.revoke((0 until 150).map { Ride("r-$it", 0) }) }
        // Part 1 has records 0–99: its op 10 is record 10, refused at once.
        assertEquals("invalid_argument", error?.code)
        assertEquals(listOf(10), error?.records)
        assertEquals(WriteResult(records = 150), error?.written)
        assertTrue(error?.message.orEmpty().endsWith("(write 1 of 2; record 10)"))
    }

    @Test
    fun `revoke gives the records given with any error once sending has started`() {
        val sdk = base(FakeService(ridesState(), statuses = listOf(200, 200, 200, 200, 401)), MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val error = caught { sdk.revoke((0 until 150).map { Ride("r-$it", 0) }) }
        assertEquals("unauthenticated", error?.code)
        assertEquals(401, error?.status)
        assertEquals(WriteResult(records = 150), error?.written)
    }

    // answers from a later service

    @Test
    fun `a field it does not know, a new status, no pending list - write goes on`() {
        val service =
            FakeService(
                mailState(),
                changes =
                    mapOf(
                        "/v1/writes" to { b ->
                            JsonObject(b - "pending" + ("status" to JsonPrimitive("partially_saved")) + ("receipt_version" to JsonPrimitive(2)))
                        },
                    ),
            )
        val sdk = base(service).build()
        runBlocking {
            sdk.init()
            assertEquals(WriteResult(records = 1, created = 1), sdk.write(listOf(Note("a"))))
        }
    }

    @Test
    fun `an answer to a write by source key without external_key_summary is a bad reply`() {
        val stripped =
            FakeService(
                ridesState(),
                changes = mapOf("/v1/writes" to { b -> JsonObject(b - "external_key_summary") }),
            )
        val sdk = base(stripped, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking { sdk.init() }
        val error = caught { sdk.write(listOf(Ride("r-1", 1))) }
        assertEquals("bad_reply", error?.code)
        assertTrue(error?.message.orEmpty().startsWith("the write answer has no external_key_summary"))
        assertEquals("bad_reply", caught { sdk.revoke(listOf(Ride("r-1", 0))) }?.code)
        // A table without a source key needs none.
        assertEquals(WriteResult(records = 1, created = 1), runBlocking { sdk.write(listOf(Note("n"))) })
    }

    @Test
    fun `a summary without one of its counts, or with one not a whole number, is a bad reply`() {
        for (summary in listOf(
            """{"created":1,"updated":0,"pending":0,"skipped":0}""",
            """{"created":"1","updated":0,"unchanged":0,"pending":0,"skipped":0}""",
            """{"created":1.5,"updated":0,"unchanged":0,"pending":0,"skipped":0}""",
            """{"created":-1,"updated":0,"unchanged":0,"pending":0,"skipped":0}""",
        )) {
            ConnectorClient.reset()
            val service =
                FakeService(
                    ridesState(),
                    changes = mapOf("/v1/writes" to { b -> JsonObject(b + ("external_key_summary" to json(summary))) }),
                )
            val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
            runBlocking { sdk.init() }
            assertEquals(summary, "bad_reply", caught { sdk.write(listOf(Ride("r-1", 1))) }?.code)
        }
    }

    @Test
    fun `a summary with a count it does not know - write goes on, counting the others`() {
        val service =
            FakeService(
                ridesState(),
                changes =
                    mapOf(
                        "/v1/writes" to { b ->
                            JsonObject(
                                b + ("external_key_summary" to json("""{"created":1,"updated":1,"unchanged":0,"pending":0,"skipped":0,"moved":1}""")),
                            )
                        },
                    ),
            )
        val sdk = base(service, MailProvider(listOf(RIDES, NOTES))).build()
        runBlocking {
            sdk.init()
            assertEquals(
                WriteResult(records = 3, created = 1, updated = 1),
                sdk.write(listOf(Ride("r-1", 1), Ride("r-2", 2), Ride("r-3", 3))),
            )
        }
    }

    @Test
    fun `a catalog without slot_id, timezone or kind, and with fields it does not know - init goes on`() {
        fun strip(t: JsonElement) = JsonObject(t.jsonObject - "kind" + ("row_count" to JsonPrimitive(3)))
        val service =
            FakeService(
                mailState(),
                changes =
                    mapOf(
                        "/v1/slots/mail" to { b ->
                            val slots =
                                b["slots"]!!.jsonArray.map { s ->
                                    val o = s.jsonObject
                                    JsonObject(
                                        o - "slot_id" - "timezone" +
                                            ("tables" to JsonArray(o["tables"]!!.jsonArray.map { strip(it) })) +
                                            ("owner" to JsonPrimitive("u_x")),
                                    )
                                }
                            JsonObject(b + ("slots" to JsonArray(slots)))
                        },
                        "/v1/slots/mail/tables" to { b ->
                            JsonObject(b + ("tables" to JsonArray(b["tables"]!!.jsonArray.map { strip(it) })))
                        },
                    ),
            )
        val sdk = base(service).build()
        runBlocking { sdk.init() }
        assertTrue(sdk.initialized)
    }

    @Test
    fun `a draft answer whose outcome is neither applied nor pending is a bad reply`() {
        for (outcome in listOf(JsonPrimitive("queued"), JsonNull)) {
            val service =
                FakeService(
                    null,
                    changes = mapOf("/v1/drafts" to { b -> JsonObject(b + ("outcome" to outcome)) }),
                )
            val error = caught { base(service).build().init() }
            assertEquals("bad_reply", error?.code)
            assertEquals("the draft answer has no draft or outcome", error?.message)
            ConnectorClient.reset()
        }
        // Adding to a slot: not taken for a draft waiting for the user.
        val grow =
            FakeService(
                SlotState(sv = 3, tables = listOf(FakeTable("messages", listOf("message_id", "received_at", "subject")))),
                changes = mapOf("/v1/drafts" to { b -> JsonObject(b + ("outcome" to JsonPrimitive("queued"))) }),
            )
        val sdk = base(grow).build()
        assertEquals("bad_reply", caught { sdk.init() }?.code)
        assertEquals(null, sdk.pending)
        assertFalse(sdk.initialized)
    }
}

// Rides from an app: a timeless table keyed by (origin, ride_id).
private val RIDES =
    TableDefinition(
        name = "rides",
        description = "One ride taken",
        time = TableTime.None,
        fields =
            listOf(
                FieldDefinition("origin", FieldType.TEXT, "The app", required = true),
                FieldDefinition("ride_id", FieldType.TEXT, "The ride's ID there", required = true),
                FieldDefinition("fare", FieldType.INTEGER, "What it cost"),
            ),
        externalKey = listOf("origin", "ride_id"),
    )

private class Ride(
    id: String,
    fare: Int,
    extra: Map<String, Any?> = emptyMap(),
) : SlotRecord() {
    private val fields = linkedMapOf<String, Any?>("origin" to "app", "ride_id" to id, "fare" to fare).apply { putAll(extra) }

    override fun table() = "rides"

    override fun fields() = fields
}

private fun ridesState() =
    SlotState(
        sv = 2,
        tables =
            listOf(
                FakeTable("rides", listOf("origin", "ride_id", "fare"), listOf("origin", "ride_id")),
                FakeTable("notes", listOf("text")),
            ),
    )
