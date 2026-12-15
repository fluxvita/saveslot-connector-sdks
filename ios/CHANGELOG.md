# @fluxvita/saveslot-connector-ios

## 0.1.1

### Patch Changes

- f7d9de1: Follow connector-ts in three places. `write` refuses a record of a table with a source key that has only its key fields, with `invalid_argument` naming it, before anything is sent (the service would refuse its empty `set` after the parts before it had taken effect). The first answer to a `write` or `revoke` by source key without `external_key_summary`, or with one of its five counts missing or not a whole number, is `bad_reply`, no longer counted from each op's `outcome`. A schema draft answered with an `outcome` other than `applied` or `pending` is `bad_reply`, no longer `schema_pending`; the `schema_pending` of a slot whose creation waits for the user no longer carries `outcome` in its `details`.
- 623c6dc: `write` refuses a record holding `NaN`, an infinity or minus infinity (a `.double`, at any depth of its fields) with `invalid_argument` naming the record, before anything is sent, as connector-ts does. Such a number was sent as `null`, so the record went with that field empty, and for a table with a source key the value synced before was cleared.
- 81e6e32: The `SlotRecord.fields()` doc now shows a `quantity` as a value and a unit, the form the service takes, instead of `"5 km"`, which it refuses.
- 772008e: `write` refuses an answer whose `status` is neither `saved` nor `pending` with `bad_reply` ("the write answer has no status"), as connector-ts does. Such a status was passed on and the write counted as done.

## 0.1.0

First release on npm.

### Minor Changes

- 9f78371: Follow connector-ts 0.2.0: `labels` on tables and fields and `CommonFields`, sent with the schema draft and left out when the service refuses them; `initialize()` adds tables and optional fields to an existing slot and returns `InitResult` with `pending`, and `write` and `revoke` throw `schema_pending` for the tables a waiting draft adds to.
  
  A refusal of a `write` or `revoke` part by the service carries `records`: the indexes, in the call, of the records whose ops it names, as connector-ts gives them.
- 57258c0: Add `revoke`: tells that the source deleted records, by source key, as connector-ts does.
