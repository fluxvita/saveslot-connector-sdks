package com.fluxvita.saveslot.connector

import com.fluxvita.saveslot.connector.internal.MAX_WAIT_MS
import com.fluxvita.saveslot.connector.internal.SaveslotClient
import com.fluxvita.saveslot.connector.internal.TableInfo
import com.fluxvita.saveslot.connector.internal.WriteOptions
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import okhttp3.Interceptor
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.ServerSocket
import java.net.URLDecoder
import kotlin.concurrent.thread

// The internal HTTP client against a fake service: as connector-ts's saveslot-client.test.ts.

private const val CREDENTIAL = "sk_conn_fictional"

private fun slotJson(
    slot: String,
    tables: List<String> = listOf("messages"),
    withZone: Boolean = true,
) = """{"slot":"$slot","slot_id":"sl_$slot","sv":2,${if (withZone) "\"timezone\":\"Asia/Shanghai\"," else ""}""" +
    """"tables":[${tables.joinToString(",") { """{"table":"$it","kind":"base","description":""}""" }}]}"""

private const val SAVED = """{"status":"saved","sv":2,"seq":7,"ops":[],"pending":[]}"""

private class Fake(
    route: (Seen) -> Answer,
    answers: List<Answer> = emptyList(),
    credential: String = CREDENTIAL,
    headers: Map<String, String> = emptyMap(),
) {
    val seen = mutableListOf<Seen>()
    val waits = mutableListOf<Long>()
    private val queue = ArrayDeque(answers)
    val client =
        SaveslotClient(
            baseUrl = "https://saveslot.example.com/base",
            credential = credential,
            httpClient = fakeHttp(seen) { queue.removeFirstOrNull() ?: route(it) },
            sleep = { waits.add(it) },
            headers = headers,
        )
}

private fun caught(f: suspend () -> Unit): SaveslotException? =
    try {
        runBlocking { f() }
        null
    } catch (e: SaveslotException) {
        e
    }

private fun writeBody(json: String) = Json.parseToJsonElement(json) as JsonObject

class SaveslotClientTest {
    @Test
    fun `reads one slot over every page of its tables, under the base path, with the credential`() {
        val page = { tables: List<String>, next: String? ->
            reply(
                200,
                """{"level":"list","total":1,"slots":[${slotJson("mail", tables)}]${next?.let { ",\"next_cursor\":\"$it\"" } ?: ""}}""",
            )
        }
        val fake = Fake({ reply(500) }, listOf(page(listOf("a", "b"), "c2"), page(listOf("c"), null)))
        val slot = runBlocking { fake.client.getSlot("mail") }
        assertEquals(listOf("a", "b", "c"), slot?.tables?.map { it.first })
        assertEquals("Asia/Shanghai", slot?.timezone)
        assertEquals(listOf("/base/v1/slots/mail", "/base/v1/slots/mail?cursor=c2"), fake.seen.map { it.path })
        assertEquals("Bearer $CREDENTIAL", fake.seen[0].headers["authorization"])
    }

    @Test
    fun `a slot the credential cannot see is null, one with no time zone is read, one with no version is a bad reply`() {
        val missing = Fake({ reply(404, """{"error":{"code":"not_found"}}""") })
        assertNull(runBlocking { missing.client.getSlot("mail") })
        // The SDK does not use the time zone: a service without it is still read.
        val zoneless = Fake({ reply(200, """{"level":"list","total":1,"slots":[${slotJson("mail", withZone = false)}]}""") })
        val slot = runBlocking { zoneless.client.getSlot("mail") }
        assertEquals("mail", slot?.slot)
        assertEquals("", slot?.timezone)
        // The version is sent back with every write: without it the SDK cannot work.
        val noVersion = slotJson("mail").replace(""""sv":2,""", "")
        val bad = Fake({ reply(200, """{"level":"list","total":1,"slots":[$noVersion]}""") })
        assertEquals("bad_reply", caught { bad.client.getSlot("mail") }?.code)
    }

    @Test
    fun `reads tables ten at a time`() {
        val names = (0 until 12).map { "t$it" }
        val fake =
            Fake({ req ->
                val asked = URLDecoder.decode(req.path.substringAfter("tables="), "UTF-8").split(",")
                reply(
                    200,
                    """{"level":"table","tables":[${asked.joinToString(",") {
                        """{"table":"$it","slot":"mail","sv":2,"kind":"base","fields":[{"name":"message_id"}]}"""
                    }}]}""",
                )
            })
        val tables = runBlocking { fake.client.getTables("mail", names) }
        assertEquals(12, tables.size)
        assertEquals(TableInfo(slot = "mail", table = "t0", sv = 2, kind = "base", fields = listOf("message_id")), tables[0])
        assertEquals(2, fake.seen.size)
    }

    @Test
    fun `writes with an idempotency key and a task`() {
        val fake = Fake({ reply(200, SAVED) })
        val request = writeBody("""{"sv":2,"ops":[{"intent":"insert","table":"mail.messages","set":{}}]}""")
        val receipt = runBlocking { fake.client.write(request, WriteOptions(idempotencyKey = "k1", task = "mail-sync")) }
        assertEquals("saved", receipt.status)
        assertEquals(request, fake.seen[0].body)
        assertEquals("k1", fake.seen[0].headers["idempotency-key"])
        assertEquals("mail-sync", fake.seen[0].headers["x-task-id"])
    }

    @Test
    fun `a write answer needs a status that is saved or pending`() {
        val request = writeBody("""{"sv":2,"ops":[{"intent":"insert","table":"mail.messages","set":{}}]}""")
        for (body in listOf("""{"sv":2,"ops":[],"pending":[]}""", """{"status":"partially_saved","pending":[]}""", """{"status":1}""")) {
            val error = caught { Fake({ reply(200, body) }).client.write(request) }
            assertEquals(body, "bad_reply", error?.code)
            assertEquals("the write answer has no status", error?.message)
        }
        for (status in listOf("saved", "pending")) {
            val receipt = runBlocking { Fake({ reply(200, """{"status":"$status","pending":[]}""") }).client.write(request) }
            assertEquals(status, receipt.status)
        }
    }

    @Test
    fun `the first answer to a write with ops by source key needs external_key_summary, a replayed one does not`() {
        val keyed =
            writeBody(
                """{"sv":2,"ops":[{"intent":"update","table":"mail.rides","external_key":{"ride_id":"r-1"},"set":{"fare":1}}]}""",
            )
        val bare = Fake({ reply(200, SAVED) })
        val error = caught { bare.client.write(keyed) }
        assertEquals("bad_reply", error?.code)
        assertEquals("the write answer has no external_key_summary", error?.message)
        val summary = """"external_key_summary":{"created":1,"updated":0,"unchanged":0,"pending":0,"skipped":0}"""
        val counted = Fake({ reply(200, SAVED.dropLast(1) + ",$summary}") })
        assertEquals(5, runBlocking { counted.client.write(keyed) }.summary?.size)
        val replayed = Fake({ reply(200, SAVED.dropLast(1) + ""","replayed":true}""") })
        assertTrue(runBlocking { replayed.client.write(keyed) }.replayed)
    }

    @Test
    fun `a draft answer needs a draft, and an outcome that is applied or pending`() {
        val document = writeBody("""{"slot":"mail"}""")
        for (body in listOf("""{"draft":"dr_1"}""", """{"draft":"dr_1","outcome":"queued"}""", """{"outcome":"applied"}""")) {
            val error = caught { Fake({ reply(200, body) }).client.submitDraft(document) }
            assertEquals(body, "bad_reply", error?.code)
            assertEquals("the draft answer has no draft or outcome", error?.message)
        }
        for (outcome in listOf("applied", "pending")) {
            val receipt = runBlocking { Fake({ reply(200, """{"draft":"dr_1","outcome":"$outcome"}""") }).client.submitDraft(document) }
            assertEquals(outcome, receipt.outcome)
        }
    }

    @Test
    fun `sends a task in any Unicode, and refuses a key it cannot send before sending`() {
        val fake = Fake({ reply(200, SAVED) })
        val empty = writeBody("""{"ops":[]}""")
        runBlocking { fake.client.write(empty, WriteOptions(task = "整理账单 · 🧾")) }
        assertEquals("整理账单 · 🧾", fake.seen[0].headers["x-task-id"])
        assertEquals("invalid_argument", caught { fake.client.write(empty, WriteOptions(task = "a\nb")) }?.code)
        assertEquals("invalid_argument", caught { fake.client.write(empty, WriteOptions(idempotencyKey = "k".repeat(257))) }?.code)
        assertEquals(1, fake.seen.size)
    }

    @Test
    fun `sends header values as UTF-8 bytes on the wire`() {
        ServerSocket(0).use { server ->
            var head = ""
            val serving =
                thread {
                    server.accept().use { socket ->
                        val input = socket.getInputStream()
                        val bytes = java.io.ByteArrayOutputStream()
                        while (!bytes.toString("ISO-8859-1").contains("\r\n\r\n")) bytes.write(input.read())
                        head = bytes.toString("UTF-8")
                        val body = """{"status":"saved","sv":2,"ops":[],"pending":[]}"""
                        socket.getOutputStream().write(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body"
                                .toByteArray(),
                        )
                    }
                }
            val client =
                SaveslotClient(
                    baseUrl = "http://127.0.0.1:${server.localPort}",
                    credential = CREDENTIAL,
                    httpClient = OkHttpClient(),
                )
            runBlocking { client.write(writeBody("""{"ops":[]}"""), WriteOptions(task = "整理账单 · 🧾")) }
            serving.join()
            assertTrue(head, head.contains("x-task-id: 整理账单 · 🧾"))
        }
    }

    @Test
    fun `an extra header that cannot be sent is refused at once, not tried again`() {
        val fake = Fake({ reply(200, "{}") }, headers = mapOf("x-trace" to "a\r\nb"))
        assertEquals("invalid_argument", caught { fake.client.getSlot("mail") }?.code)
        assertEquals(0, fake.seen.size)
    }

    @Test
    fun `a credential that cannot be sent is an invalid_argument with no cause quoting it`() {
        val fake = Fake({ reply(200, "{}") }, credential = "slt_secret\nline2")
        val error = caught { fake.client.getSlot("mail") }
        assertEquals("invalid_argument", error?.code)
        assertEquals(mapOf("header" to "Authorization"), error?.details)
        assertNull(error?.cause)
        assertFalse(error?.message.orEmpty().contains("secret"))
        assertEquals(0, fake.seen.size)
    }

    @Test
    fun `tries again after 503 as Retry-After says, under the same key`() {
        val fake = Fake({ reply(200, SAVED) }, listOf(reply(503, headers = mapOf("retry-after" to "2"))))
        runBlocking { fake.client.write(writeBody("""{"ops":[]}"""), WriteOptions(idempotencyKey = "k1")) }
        assertEquals(listOf(2000L), fake.waits)
        assertEquals(listOf("k1", "k1"), fake.seen.map { it.headers["idempotency-key"] })
    }

    @Test
    fun `waits at most MAX_WAIT_MS, whatever Retry-After says`() {
        val fake = Fake({ reply(200, SAVED) }, listOf(reply(429, headers = mapOf("retry-after" to "86400"))))
        runBlocking { fake.client.write(writeBody("""{"ops":[]}""")) }
        assertEquals(listOf(MAX_WAIT_MS), fake.waits)
    }

    @Test
    fun `gives the service's error code, and never the credential`() {
        val fake = Fake({ reply(401, """{"error":{"code":"unauthenticated","message":"the token is not valid"}}""") })
        val error = caught { fake.client.getSlot("mail") }
        assertEquals("unauthenticated", error?.code)
        assertEquals(401, error?.status)
        assertFalse(error?.message.orEmpty().contains(CREDENTIAL))
    }

    @Test
    fun `gives up as unreachable after the retries`() {
        val fake = Fake({ Answer.Fail(IOException("connection refused")) })
        assertEquals("unreachable", caught { fake.client.getSlot("mail") }?.code)
        assertEquals(5, fake.seen.size)
    }

    @Test
    fun `refuses a bad base URL and an empty credential`() {
        assertEquals("invalid_config", caught { SaveslotClient(baseUrl = "not a url", credential = "x") }?.code)
        assertEquals("invalid_config", caught { SaveslotClient(baseUrl = "https://saveslot.example.com", credential = "") }?.code)
    }

    @Test
    fun `reads the answer's body on OkHttp's thread, not the caller's`() {
        val readOn = mutableListOf<Thread>()
        val text = """{"level":"list","total":1,"slots":[${slotJson("mail")}]}"""
        val client = clientAnswering { Buffer().writeUtf8(text).also { readOn.add(Thread.currentThread()) } }
        val caller = Thread.currentThread()
        val slot = runBlocking { client.getSlot("mail") }
        assertEquals("Asia/Shanghai", slot?.timezone)
        assertEquals(1, readOn.size)
        assertTrue("read on the caller's thread", readOn[0] !== caller)
    }

    @Test
    fun `a body that breaks off is a bad reply, not retried, as in connector-ts`() {
        var calls = 0
        val client =
            clientAnswering {
                calls++
                object : okio.Source by Buffer() {
                    override fun read(
                        sink: Buffer,
                        byteCount: Long,
                    ): Long = throw IOException("connection reset")
                }.buffer()
            }
        assertEquals("bad_reply", caught { client.getSlot("mail") }?.code)
        assertEquals(1, calls)
    }
}

/** A client whose every answer is 200 with a body read from [source], made when it is read. */
private fun clientAnswering(source: () -> BufferedSource): SaveslotClient {
    val body =
        object : ResponseBody() {
            override fun contentType(): MediaType = "application/json".toMediaType()

            override fun contentLength(): Long = -1

            override fun source(): BufferedSource = lazy.value

            private val lazy = lazy { source() }
        }
    val http =
        OkHttpClient
            .Builder()
            .addInterceptor(
                Interceptor { chain ->
                    Response
                        .Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("")
                        .body(body)
                        .build()
                },
            ).build()
    return SaveslotClient(
        baseUrl = "https://saveslot.example.com/base",
        credential = CREDENTIAL,
        httpClient = http,
        sleep = {},
    )
}
