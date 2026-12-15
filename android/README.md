# saveslot connector SDK for Android

`@fluxvita/saveslot-connector-android`: the SDK for writing a saveslot connector in an Android app, and the project template a connector starts from. The SDK is a Kotlin translation of the TypeScript SDK (`@fluxvita/saveslot-connector-ts`), API by API: the same calls, behavior and error codes, in Kotlin's idiom.

## What is here

| Path | What |
|---|---|
| `sdk/` | The SDK: an Android library, package `com.fluxvita.saveslot.connector` |
| `app/` | The demo, and the template: a Compose app with one provider, one record type and a Sync button |
| `gradle/libs.versions.toml` | Every build setting, with the template's defaults |
| `saveslot-template.json` | What the CLI asks, copies, replaces and renames when it creates a project from this template |

Open this directory in Android Studio: it builds and runs as it is.

## Build settings

All of them are in `gradle/libs.versions.toml`. The defaults:

| Setting | Default |
|---|---|
| `minSdk` | 26 (the SDK's minimum: lower fails the build) |
| `targetSdk` / `compileSdk` | 37 |
| `kotlin` | 2.2.10 (also the Compose compiler plugin's version) |
| `agp` (Android Gradle Plugin) | 9.5.2 |
| `jvmTarget` | 17 |
| `composeBom` | 2026.03.00 |
| `applicationId` / `versionCode` / `versionName` | `com.example.demo` / 1 / 1.0 |

Change a value in the file and the build uses it. In a project the CLI creates, the values given at creation are written into the file; after that it is yours, and `npm update` of the SDK never rewrites it. The SDK module builds with the project's settings (Kotlin, `compileSdk`, Java version), except its minimum Android version.

## Using the SDK

```kotlin
val sdk = ConnectorClient.builder()
    .setManifest(manifest)          // how the connector describes itself
    .setBaseUrl("https://saveslot.example.com")
    .setCredential(credential)      // a connection credential
    .setProvider(MyProvider())      // declares the slot and its tables
    .build()                        // once per process; ConnectorClient.with() reaches it anywhere

sdk.init()                          // suspend: creates the slot when it does not exist, checks it (and adds to it) when it does
val result = sdk.write(records, key = runKey)   // suspend: records as inserts; the key makes a retry safe
```

`init` and `write` are `suspend` functions. Errors are `SaveslotException`, with the same `code`s as the TypeScript SDK; see its README for the rules (table names, field types, idempotency keys, retries). The differences on Android:

| connector-ts | Android |
|---|---|
| `ConnectorPlatform.Android` | `ConnectorPlatform.ANDROID` (an enum; `.value` is `"android"`) |
| `init()` resolves with `{ pending }` | `suspend fun init(): InitResult`; `InitResult.pending` is a `PendingDraft?` |
| `commonFields.startAt` | `CommonFields.startAt` (an object) |
| `{ ...commonFields.startAt, required: true }` | `CommonFields.startAt.copy(required = true)` |
| `SlotRecord.fields()` returns an object | returns `Map<String, Any?>`: text, numbers, booleans, null, lists, maps |
| `write(records, { key, task })` | `write(records, key = …, task = …)` |
| `revoke(records, { key, task })` | `revoke(records, key = …, task = …)` |
| `SaveslotError` | `SaveslotException` |
| `setFetch(fetch)` | `setHttpClient(OkHttpClient)` |
| `User-Agent: saveslot-connector-ts/…` | `User-Agent: saveslot-connector-android/…` |

### Names in people's languages

`labels` on a `TableDefinition` or a `FieldDefinition` say what it is called in people's languages, by BCP 47 language tag: `labels = mapOf("en" to "Weight", "zh-CN" to "体重")`, so a host can show them rather than a field's name. Values are 1–200 characters; `addTable` throws `invalid_schema` for a key that is not a language tag or a label out of that range. Give at least `en`. Fields many sources share are ready in `CommonFields`, with their labels: `startAt` (`start_at`), `endAt` (`end_at`), `sourceApp` (`source_app`) and `device` (`device`); use one as it is, or changed with `copy`.

Labels are for connector-core, which keeps them with the layout and gives them to the host. A slot's own schema has no labels: when the SDK talks to the service itself, the service refuses the key, and `init` sends the draft again without any labels.

### A connector that grows

A later version of a connector may declare more than the slot an earlier one made: new tables, and new optional fields of its tables. `init` reads the slot's schema document (`GET /v1/slots/{slot}/schema`) and sends one draft on that version (`base_version`) that lists only the tables it adds or adds fields to; when another installation changed the slot first (`draft_outdated`), it reads it again and drafts again, at most 3 times. A required field the slot lacks, or another source key, is still `schema_mismatch`, before anything is sent.

When the draft waits for the user (the service asks for it when a field is added to a table that has rows), `init` still succeeds: `InitResult.pending` (also `sdk.pending`) names the draft and the tables it adds to. `write` and `revoke` throw `schema_pending` for those tables, and the other tables are written as usual. Call `init()` again to find out: it reads the slot again without sending the draft again, and gives `pending = null` once it applied.

### Writing by source key

A table that declares `externalKey` (the fields that identify a record in the system it comes from, e.g. `listOf("origin", "ride_id")`) is written by that key: the first record with a key adds a row, later ones update that row, and one sent again unchanged records nothing. A change the user made in saveslot is not overwritten. `WriteResult` counts each record once: `created`, `updated`, `unchanged`, `awaiting` (waits for the user), `skipped` (the user revoked the row) or `replayed`. A record lacking a key field, a record with only its key fields (it would have nothing to write), or two records with the same key in one `write`, is `invalid_argument` before anything is sent; at `init`, an existing slot whose table has another key is `schema_mismatch`.

### Revoking by source key

`revoke(records, key = …, task = …)` tells that the source deleted records: one revoke by source key for each record, grouped by table, at most 100 to a write. Each record names its table and its source key's values; other fields are ignored. Only tables that declare a source key can be revoked from. `key` makes a retry safe, as for `write`. `RevokeResult` counts each record once: `revoked` (taken away), `absent` (not there, or already revoked) or `replayed`.

connector-core takes revokes by source key; the service does not yet, and refuses them.

## Trying the demo

Run `app` on a device or an emulator, enter the service's address and a connection credential, and tap Sync: the demo creates the slot `demo` with one table, `taps`, and writes one record per tap.

Debug builds may reach a development service over plain `http`, on the local network or on the emulator's host (`http://10.0.2.2:<port>`). Since Android 17, an app needs the `ACCESS_LOCAL_NETWORK` permission to reach a local address: debug builds declare it (`app/src/debug/AndroidManifest.xml`) and the demo asks for it on Sync. A connector that reaches the service over the internet needs neither.

## Checks

```sh
./gradlew :saveslot-connector:testDebugUnitTest   # the SDK's unit tests
./gradlew :app:assembleDebug                       # the demo
```

From the repository root, `pnpm check:android` runs both.
