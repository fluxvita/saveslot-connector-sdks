---
"@fluxvita/saveslot-connector-flutter": patch
---

Follow connector-ts in three places. `write` refuses a record of a table with a source key that has only its key fields, with `invalid_argument` naming it, before anything is sent (the service would refuse its empty `set` after the parts before it had taken effect). The first answer to a `write` or `revoke` by source key without `external_key_summary`, or with one of its five counts missing or not a whole number, is `bad_reply`, no longer counted from each op's `outcome`. A schema draft answered with an `outcome` other than `applied` or `pending` is `bad_reply`, no longer `schema_pending`; the `schema_pending` of a slot whose creation waits for the user no longer carries `outcome` in its `details`.
