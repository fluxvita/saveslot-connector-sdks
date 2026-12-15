---
"@fluxvita/saveslot-connector-android": patch
---

`write` refuses an answer whose `status` is neither `saved` nor `pending` with `bad_reply` ("the write answer has no status"), as connector-ts does. Such a status was passed on and the write counted as done.
