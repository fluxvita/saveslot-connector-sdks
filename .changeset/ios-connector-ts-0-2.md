---
"@fluxvita/saveslot-connector-ios": minor
---

Follow connector-ts 0.2.0: `labels` on tables and fields and `CommonFields`, sent with the schema draft and left out when the service refuses them; `initialize()` adds tables and optional fields to an existing slot and returns `InitResult` with `pending`, and `write` and `revoke` throw `schema_pending` for the tables a waiting draft adds to.
