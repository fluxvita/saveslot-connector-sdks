package com.example.demo

import com.fluxvita.saveslot.connector.SlotRecord
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/** One record of the `taps` table: how one thing the connector collected becomes a row. */
class DemoRecord(
    private val tapId: String,
    private val tappedAt: ZonedDateTime,
    private val device: String,
) : SlotRecord() {
    override fun table() = "taps"

    override fun fields() =
        mapOf(
            "tap_id" to tapId,
            // A time is RFC 3339 text with its zone: 2026-11-24T15:00:00+08:00[Asia/Shanghai].
            "tapped_at" to tappedAt.truncatedTo(ChronoUnit.SECONDS).format(DateTimeFormatter.ISO_ZONED_DATE_TIME),
            "device" to device,
        )
}
