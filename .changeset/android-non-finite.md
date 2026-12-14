---
"@fluxvita/saveslot-connector-android": patch
---

`write` refuses a record holding `NaN`, an infinity or minus infinity (a `Double` or `Float`, at any depth of its fields) with `invalid_argument` naming the record, before anything is sent, as connector-ts does. Such a number was sent as `null`, so the record went with that field empty, and for a table with a source key the value synced before was cleared.
