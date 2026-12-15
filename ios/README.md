# saveslot connector SDK for iOS

`@fluxvita/saveslot-connector-ios`: the SDK for writing a saveslot connector in an iOS app, and the project template a connector starts from. The SDK is a Swift translation of the TypeScript SDK (`@fluxvita/saveslot-connector-ts`), API by API: the same calls, behavior and error codes, in Swift's idiom (async/await).

## What is here

| Path | What |
|---|---|
| `Package.swift`, `Sources/SaveslotConnector/` | The SDK: the Swift package `SaveslotConnector` (iOS 16, macOS 13 for its tests) |
| `Tests/SaveslotConnectorTests/` | The SDK's tests, against a fake service |
| `App/Demo.xcodeproj`, `App/Demo/` | The demo, and the template: a SwiftUI app with one provider, one record type and a Sync button. It depends on the SDK as a local Swift package (`..`) |
| `App/Config/Project.xcconfig` | Every build setting of the app, with the template's defaults |
| `saveslot-template.json` | What the CLI asks, copies, replaces and renames when it creates a project from this template |

Open `App/Demo.xcodeproj` in Xcode: it builds and runs as it is. Files added to `App/Demo/` join the target by themselves (a synchronized folder).

## Build settings

All of them are in `App/Config/Project.xcconfig`. The defaults:

| Setting | Default |
|---|---|
| `PRODUCT_BUNDLE_IDENTIFIER` | `com.example.demo` |
| `INFOPLIST_KEY_CFBundleDisplayName` | `Saveslot Demo` |
| `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` | 1.0 / 1 |
| `IPHONEOS_DEPLOYMENT_TARGET` | 16.0 (the SDK's minimum: lower fails the build) |
| `SWIFT_VERSION` | 6.0 |
| `DEVELOPMENT_TEAM` | Empty: set your Team ID to run on a device |

Change a value in the file and the build uses it. In a project the CLI creates, the values given at creation are written into the file; after that it is yours, and `npm update` of the SDK never rewrites it.

## Using the SDK

```swift
import SaveslotConnector

let sdk = try ConnectorClient.builder()
    .setManifest(manifest)          // how the connector describes itself
    .setBaseUrl("https://saveslot.example.com")
    .setCredential(credential)      // a connection credential
    .setProvider(MyProvider())      // declares the slot and its tables
    .build()                        // once per process; ConnectorClient.with() reaches it anywhere

try await sdk.initialize()          // creates the slot when it does not exist, checks it (and adds to it) when it does
let result = try await sdk.write(records, key: runKey)   // records as inserts; the key makes a retry safe
```

`ConnectorClient` is an actor. Errors are `SaveslotError`, with the same `code`s as the TypeScript SDK; see its README for the rules (table names, field types, idempotency keys, retries). The differences on iOS:

| connector-ts | iOS |
|---|---|
| `init()` | `initialize()` (`init` is Swift's initializer), returning `InitResult` (`@discardableResult`) |
| `commonFields.startAt` | `CommonFields.startAt` (a namespace of static fields) |
| `{ ...commonFields.startAt, required: true }` | `var start = CommonFields.startAt; start.required = true` |
| `ConnectorPlatform.Ios` | `ConnectorPlatform.ios` (an enum; `.rawValue` is `"ios"`) |
| `SlotRecord` (a class) | `SlotRecord` (a protocol); `fields()` returns `[String: JSONValue]`, written with literals: `"text"`, `5`, `1.5`, `true`, `nil`, `[…]`, `[:]` |
| `write(records, { key, task })` | `write(records, key: …, task: …)` |
| `revoke(records, { key, task })` | `revoke(records, key: …, task: …)` |
| `setTimeout(ms)` | `setTimeout(Duration)`, e.g. `.seconds(10)` |
| `setFetch(fetch)` | `setSession(URLSession)` |
| `User-Agent: saveslot-connector-ts/…` | `User-Agent: saveslot-connector-ios/…` |

Records go out as JSON with object members sorted by name, so a write sent again under its key is the same request.

### Names in people's languages

`labels` say what a table or a field is called in people's languages, so a host can show "Weight" or "体重" rather than a field's name. Keys are BCP 47 language tags (`en`, `zh-CN`, `zh-Hant`), values 1–200 characters; `addTable` throws `invalid_schema` otherwise. Give at least `en`. Fields many sources share are ready in `CommonFields`, with their labels: `startAt` (`start_at`), `endAt` (`end_at`), `sourceApp` (`source_app`) and `device`.

```swift
TableDefinition(
    name: "readings", description: "One reading", labels: ["en": "Readings", "zh-CN": "读数"],
    time: .event(field: "start_at"),
    fields: [CommonFields.startAt, CommonFields.sourceApp])
```

Labels are for connector-core, which keeps them with the layout. A slot's own schema has no labels: when the service refuses the key, `initialize()` sends the draft again without any labels.

### A connector that grows

A later version of a connector may declare more than the slot an earlier one made: new tables, and new optional fields of its tables. `initialize()` reads the slot's schema document and adds them in one draft on its version; when another installation changed the slot first (`draft_outdated`), it reads it again and drafts again, at most 3 times. A required field the slot lacks, or another source key, is `schema_mismatch`, before anything is sent.

When the draft waits for the user (the service asks when a field is added to a table that has rows), `initialize()` still succeeds and returns `InitResult(pending:)` naming the draft and its tables (also `sdk.pending`). Those tables are not written to until it applies: `write` and `revoke` throw `schema_pending` for them, and the other tables are written as usual. Call `initialize()` again to find out: it reads the slot again without sending the draft again, and returns `pending: nil` once it applied.

### Writing by source key

A table that declares `externalKey` (the fields that identify a record in the system it comes from, e.g. `["origin", "ride_id"]`) is written by that key: the first record with a key adds a row, later ones update that row, and one sent again unchanged records nothing. A change the user made in saveslot is not overwritten. `WriteResult` counts each record once: `created`, `updated`, `unchanged`, `awaiting` (waits for the user), `skipped` (the user revoked the row) or `replayed`. A record lacking a key field, a record with only its key fields (it would have nothing to write), or two records with the same key in one `write`, is `invalid_argument` before anything is sent; at `initialize()`, an existing slot whose table has another key is `schema_mismatch`.

### Revoking by source key

`revoke(records, key: …, task: …)` tells that the source deleted records: one revoke by source key for each record, grouped by table, at most 100 to a write. Each record names its table and its source key's values; other fields are ignored. Only tables that declare a source key can be revoked from. `key` makes a retry safe, as for `write`. `RevokeResult` counts each record once: `revoked` (taken away), `absent` (not there, or already revoked) or `replayed`.

connector-core takes revokes by source key; the service does not yet, and refuses them.

## Trying the demo

Run the `Demo` scheme on a simulator or a device, enter the service's address and a connection credential, and tap Sync: the demo creates the slot `demo` with one table, `taps`, and writes one record per tap.

Debug builds may reach a development service over plain `http` on the local network, or on the Mac running the simulator (`http://localhost:<port>`): `App/Config/Debug-Info.plist`, used by debug builds only, allows local networking and says why the app asks for local network access. A connector that reaches the service over https on the internet needs neither.

## Checks

```sh
swift test                                                   # the SDK's tests
xcodebuild -project App/Demo.xcodeproj -scheme Demo \
  -destination 'generic/platform=iOS Simulator' build        # the demo
```

From the repository root, `pnpm check:ios` runs both. They need macOS with Xcode.
