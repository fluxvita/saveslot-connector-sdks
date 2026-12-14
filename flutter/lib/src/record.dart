/// One record to write. Extend it for each kind of record the connector collects, e.g. a
/// `MailMessage` that maps a fetched message to the `messages` table.
abstract class SlotRecord {
  const SlotRecord();

  /// The table the record goes into, as declared in `defineSchema`.
  String table();

  /// Field name → value, written as the operation contract writes values: text for `text` and
  /// `enum`, `{'value': '5', 'unit': 'km'}` for a `quantity`, RFC 3339 text for a time. A value is
  /// text, a number, a boolean, null, a list of values or a map of text to values.
  Map<String, Object?> fields();
}

/// What a `write` did, summed over its writes. Each record given is counted once, in [created],
/// [updated], [unchanged], [awaiting], [skipped] or [replayed], as its part of the write ended.
class WriteResult {
  /// Records given.
  final int records;

  /// Rows added by this call.
  final int created;

  /// Records written by source key that changed the row they found.
  final int updated;

  /// Records written by source key that brought nothing new: as last delivered, or kept from a
  /// change made in saveslot since. No event is recorded for them.
  final int unchanged;

  /// Records written by source key whose changes all wait for the user: the row was changed in
  /// saveslot since the last delivery, or the change needs a confirmation. Their items are in
  /// [pending].
  final int awaiting;

  /// Records written by source key and not written: the user revoked the row the key found, or a
  /// deletion that can still be undone holds the key. They are not written back.
  final int skipped;

  /// Records in writes the service had already applied under the same key: sent again, applied
  /// once, so not counted in [created] again.
  final int replayed;

  /// Items left for the user to resolve (conflicts, confirmations, suspected duplicates).
  final int pending;

  const WriteResult({
    this.records = 0,
    this.created = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.awaiting = 0,
    this.skipped = 0,
    this.replayed = 0,
    this.pending = 0,
  });

  @override
  bool operator ==(Object other) =>
      other is WriteResult &&
      other.records == records &&
      other.created == created &&
      other.updated == updated &&
      other.unchanged == unchanged &&
      other.awaiting == awaiting &&
      other.skipped == skipped &&
      other.replayed == replayed &&
      other.pending == pending;

  @override
  int get hashCode =>
      Object.hash(records, created, updated, unchanged, awaiting, skipped, replayed, pending);

  @override
  String toString() =>
      'WriteResult(records: $records, created: $created, updated: $updated, '
      'unchanged: $unchanged, awaiting: $awaiting, skipped: $skipped, replayed: $replayed, '
      'pending: $pending)';
}

/// What a `revoke` did. Each record given is counted once, in [revoked], [absent] or [replayed].
class RevokeResult {
  /// Records given.
  final int records;

  /// Records taken away.
  final int revoked;

  /// Records that were not there, or already revoked.
  final int absent;

  /// Records in writes already applied under the same key.
  final int replayed;

  const RevokeResult({this.records = 0, this.revoked = 0, this.absent = 0, this.replayed = 0});

  @override
  bool operator ==(Object other) =>
      other is RevokeResult &&
      other.records == records &&
      other.revoked == revoked &&
      other.absent == absent &&
      other.replayed == replayed;

  @override
  int get hashCode => Object.hash(records, revoked, absent, replayed);

  @override
  String toString() =>
      'RevokeResult(records: $records, revoked: $revoked, absent: $absent, replayed: $replayed)';
}
