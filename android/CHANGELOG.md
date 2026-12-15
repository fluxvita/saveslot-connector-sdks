# @fluxvita/saveslot-connector-android

## 0.1.1

### Patch Changes

- f7d9de1: Follow connector-ts in three places. `write` refuses a record of a table with a source key that has only its key fields, with `invalid_argument` naming it, before anything is sent (the service would refuse its empty `set` after the parts before it had taken effect). The first answer to a `write` or `revoke` by source key without `external_key_summary`, or with one of its five counts missing or not a whole number, is `bad_reply`, no longer counted from each op's `outcome`. A schema draft answered with an `outcome` other than `applied` or `pending` is `bad_reply`, no longer `schema_pending`; the `schema_pending` of a slot whose creation waits for the user no longer carries `outcome` in its `details`.
- 623c6dc: `write` refuses a record holding `NaN`, an infinity or minus infinity (a `Double` or `Float`, at any depth of its fields) with `invalid_argument` naming the record, before anything is sent, as connector-ts does. Such a number was sent as `null`, so the record went with that field empty, and for a table with a source key the value synced before was cleared.
- 81e6e32: The `SlotRecord.fields()` doc now shows a `quantity` as a value and a unit, the form the service takes, instead of `"5 km"`, which it refuses.
- 772008e: `write` refuses an answer whose `status` is neither `saved` nor `pending` with `bad_reply` ("the write answer has no status"), as connector-ts does. Such a status was passed on and the write counted as done.

## 0.1.0

First release on npm.

### Minor Changes

- 9f78371: Follow connector-ts 0.2.0. Tables and fields take `labels` (what they are called in people's languages, by BCP 47 language tag), and `CommonFields` gives `start_at`, `end_at`, `source_app` and `device` with their labels; against the service, which keeps no labels, `init` sends the draft again without them. `init()` adds the tables and optional fields a slot that exists lacks, in one draft on its schema version, and returns `InitResult`: when that draft waits for the user, `pending` names it, and `write` and `revoke` throw `schema_pending` for its tables only.
  
  A refusal of a `write` or `revoke` part by the service carries `records`: the indexes, in the call, of the records whose ops it names, as connector-ts gives them.
- 57258c0: Add `revoke`: tells that the source deleted records, by source key, as connector-ts does.
