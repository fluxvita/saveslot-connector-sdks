# @fluxvita/saveslot-connector-flutter

## 0.1.0

First release on npm.

### Minor Changes

- 9f78371: Follow connector-ts 0.2.0: `labels` on tables and fields, and `CommonFields` (`start_at`, `end_at`, `source_app`, `device`) with their labels, left out when the service refuses them. `init()` adds declared tables and optional fields to an existing slot in one draft on its schema (drafting again on `draft_outdated`, at most 3 times) and returns `InitResult`; when that draft waits for the user, `pending` names it, and `write` and `revoke` throw `schema_pending` for its tables only.
  
  A refusal of a `write` or `revoke` part by the service carries `records`: the indexes, in the call, of the records whose ops it names, as connector-ts gives them.
- 57258c0: Add `revoke`: tells that the source deleted records, by source key, as connector-ts does.
