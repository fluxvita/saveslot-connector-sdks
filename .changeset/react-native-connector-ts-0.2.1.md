---
"@fluxvita/saveslot-connector-react-native": patch
---

The template depends on connector-ts 0.2.1, which refuses a record holding NaN or an infinity before sending it instead of sending that field as `null` and clearing the value synced before.
