package com.fluxvita.saveslot.connector

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import java.io.IOException

/** A request as the fake service saw it. */
data class Seen(
    val method: String,
    /** The path and query, as sent (percent-encoded). */
    val path: String,
    /** Header names in lower case. */
    val headers: Map<String, String>,
    val raw: String?,
) {
    val body: JsonElement? get() = raw?.let { Json.parseToJsonElement(it) }
}

/** An answer of the fake service: a status, a JSON body and headers, or a failure to connect. */
sealed class Answer {
    data class Reply(
        val status: Int,
        val body: String? = null,
        val headers: Map<String, String> = emptyMap(),
    ) : Answer()

    data class Fail(
        val error: IOException,
    ) : Answer()
}

fun reply(
    status: Int,
    body: String? = null,
    headers: Map<String, String> = emptyMap(),
) = Answer.Reply(status, body, headers)

/** An OkHttp client whose every request is answered by [route], without the network. */
fun fakeHttp(
    seen: MutableList<Seen>,
    route: (Seen) -> Answer,
): OkHttpClient =
    OkHttpClient
        .Builder()
        .addInterceptor(
            Interceptor { chain ->
                val request = chain.request()
                val s = seenOf(request)
                seen.add(s)
                when (val answer = route(s)) {
                    is Answer.Fail -> throw answer.error
                    is Answer.Reply -> response(request, answer)
                }
            },
        ).build()

private fun seenOf(request: Request): Seen {
    val raw =
        request.body?.let {
            val buffer = Buffer()
            it.writeTo(buffer)
            buffer.readUtf8()
        }
    val path = request.url.encodedPath + (request.url.encodedQuery?.let { "?$it" } ?: "")
    val headers = request.headers.associate { (name, value) -> name.lowercase() to value }
    return Seen(request.method, path, headers, raw)
}

private fun response(
    request: Request,
    answer: Answer.Reply,
): Response {
    val builder =
        Response
            .Builder()
            .request(request)
            .protocol(Protocol.HTTP_1_1)
            .code(answer.status)
            .message("")
            .body((answer.body ?: "").toResponseBody("application/json".toMediaType()))
    answer.headers.forEach { (k, v) -> builder.header(k, v) }
    return builder.build()
}
