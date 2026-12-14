package com.fluxvita.saveslot.connector

/**
 * One record to write. Extend it for each kind of record the connector collects, e.g. a
 * `MailMessage` that maps a fetched message to the `messages` table.
 */
abstract class SlotRecord {
    /** The table the record goes into, as declared in `defineSchema`. */
    abstract fun table(): String

    /**
     * Field name → value, written as the operation contract writes values: text for `text` and
     * `enum`, `mapOf("value" to "5", "unit" to "km")` for a `quantity`, RFC 3339 text for a time.
     * A value is text, a number, a boolean, null, a list of values or a map of text to values.
     */
    abstract fun fields(): Map<String, Any?>
}

/**
 * What a `write` did, summed over its writes. Each record given is counted once, in [created],
 * [updated], [unchanged], [awaiting], [skipped] or [replayed], as its part of the write ended.
 */
data class WriteResult(
    /** Records given. */
    val records: Int = 0,
    /** Rows added by this call. */
    val created: Int = 0,
    /** Records written by source key that changed the row they found. */
    val updated: Int = 0,
    /**
     * Records written by source key that brought nothing new: as last delivered, or kept from a
     * change made in saveslot since. No event is recorded for them.
     */
    val unchanged: Int = 0,
    /**
     * Records written by source key whose changes all wait for the user: the row was changed in
     * saveslot since the last delivery, or the change needs a confirmation. Their items are in
     * [pending].
     */
    val awaiting: Int = 0,
    /**
     * Records written by source key and not written: the user revoked the row the key found, or a
     * deletion that can still be undone holds the key. They are not written back.
     */
    val skipped: Int = 0,
    /**
     * Records in writes the service had already applied under the same key: sent again, applied
     * once, so not counted in [created] again.
     */
    val replayed: Int = 0,
    /** Items left for the user to resolve (conflicts, confirmations, suspected duplicates). */
    val pending: Int = 0,
)

/** What a `revoke` did. Each record given is counted once, in [revoked], [absent] or [replayed]. */
data class RevokeResult(
    /** Records given. */
    val records: Int = 0,
    /** Records taken away. */
    val revoked: Int = 0,
    /** Records that were not there, or already revoked. */
    val absent: Int = 0,
    /** Records in writes already applied under the same key. */
    val replayed: Int = 0,
)
