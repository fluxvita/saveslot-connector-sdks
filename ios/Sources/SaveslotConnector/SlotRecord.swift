// What a connector writes: records. The developer conforms its own record types to `SlotRecord`;
// the SDK turns them into writes.

/// One record to write. Conform a type to it for each kind of record the connector collects, e.g.
/// a `MailMessage` that maps a fetched message to the `messages` table.
public protocol SlotRecord: Sendable {
    /// The table the record goes into, as declared in `defineSchema`.
    func table() -> String
    /// Field name → value, written as the operation contract writes values: text for `text` and
    /// `enum`, `["value": "5", "unit": "km"]` for a `quantity`, RFC 3339 text for a time.
    func fields() -> [String: JSONValue]
}

/// What a `write` did, summed over its writes. Each record given is counted once, in `created`,
/// `updated`, `unchanged`, `awaiting`, `skipped` or `replayed`, as its part of the write ended.
public struct WriteResult: Sendable, Hashable {
    /// Records given.
    public var records: Int
    /// Rows added by this call.
    public var created: Int
    /// Records written by source key that changed the row they found.
    public var updated: Int
    /// Records written by source key that brought nothing new: as last delivered, or kept from a
    /// change made in saveslot since. No event is recorded for them.
    public var unchanged: Int
    /// Records written by source key whose changes all wait for the user: the row was changed in
    /// saveslot since the last delivery, or the change needs a confirmation. Their items are in
    /// `pending`.
    public var awaiting: Int
    /// Records written by source key and not written: the user revoked the row the key found, or a
    /// deletion that can still be undone holds the key. They are not written back.
    public var skipped: Int
    /// Records in writes the service had already applied under the same key: sent again, applied
    /// once, so not counted in `created` again.
    public var replayed: Int
    /// Items left for the user to resolve (conflicts, confirmations, suspected duplicates).
    public var pending: Int

    public init(
        records: Int = 0, created: Int = 0, updated: Int = 0, unchanged: Int = 0, awaiting: Int = 0,
        skipped: Int = 0, replayed: Int = 0, pending: Int = 0
    ) {
        self.records = records
        self.created = created
        self.updated = updated
        self.unchanged = unchanged
        self.awaiting = awaiting
        self.skipped = skipped
        self.replayed = replayed
        self.pending = pending
    }
}

/// What a `revoke` did. Each record given is counted once, in `revoked`, `absent` or `replayed`.
public struct RevokeResult: Sendable, Hashable {
    /// Records given.
    public var records: Int
    /// Records taken away.
    public var revoked: Int
    /// Records that were not there, or already revoked.
    public var absent: Int
    /// Records in writes already applied under the same key.
    public var replayed: Int

    public init(records: Int = 0, revoked: Int = 0, absent: Int = 0, replayed: Int = 0) {
        self.records = records
        self.revoked = revoked
        self.absent = absent
        self.replayed = replayed
    }
}
