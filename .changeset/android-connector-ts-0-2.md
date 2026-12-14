---
"@fluxvita/saveslot-connector-android": minor
---

Follow connector-ts 0.2.0. Tables and fields take `labels` (what they are called in people's languages, by BCP 47 language tag), and `CommonFields` gives `start_at`, `end_at`, `source_app` and `device` with their labels; against the service, which keeps no labels, `init` sends the draft again without them. `init()` adds the tables and optional fields a slot that exists lacks, in one draft on its schema version, and returns `InitResult`: when that draft waits for the user, `pending` names it, and `write` and `revoke` throw `schema_pending` for its tables only.

A refusal of a `write` or `revoke` part by the service carries `records`: the indexes, in the call, of the records whose ops it names, as connector-ts gives them.
