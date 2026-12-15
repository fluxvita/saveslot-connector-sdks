# @fluxvita/saveslot-connector-react-native

## 0.1.1

### Patch Changes

- e49c66f: The template depends on connector-ts 0.2.1, which refuses a record holding NaN or an infinity before sending it instead of sending that field as `null` and clearing the value synced before.

## 0.1.0

First release on npm.

### Minor Changes

- 9f78371: The template depends on `@fluxvita/saveslot-connector-ts` `^0.2.0` (it was `^0.0.1`, which never resolves to a later minor version), so a project created from it gets `revoke`, `labels` and `commonFields`, and an `init()` that adds tables and optional fields to a slot that exists.
