# @fluxvita/saveslot-connector-ios

## 0.1.0

First release on npm.

### Minor Changes

- 9f78371: Follow connector-ts 0.2.0: `labels` on tables and fields and `CommonFields`, sent with the schema draft and left out when the service refuses them; `initialize()` adds tables and optional fields to an existing slot and returns `InitResult` with `pending`, and `write` and `revoke` throw `schema_pending` for the tables a waiting draft adds to.
  
  A refusal of a `write` or `revoke` part by the service carries `records`: the indexes, in the call, of the records whose ops it names, as connector-ts gives them.
- 57258c0: Add `revoke`: tells that the source deleted records, by source key, as connector-ts does.
