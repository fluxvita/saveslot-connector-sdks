# saveslot connector SDK for Flutter

`@fluxvita/saveslot-connector-flutter`: the SDK for writing a saveslot connector in a Flutter app, and the project template a connector starts from.

The SDK is a Dart package, `saveslot_connector`, in this directory: a translation of the TypeScript SDK (`@fluxvita/saveslot-connector-ts`), API by API. It is pure Dart on `package:http`, so it runs wherever Flutter runs: Android, iOS, web, macOS, Windows and Linux.

## What is here

| Path | What |
|---|---|
| `lib/`, `test/` | The SDK and its tests |
| `example/` | The demo, and the template: a Flutter app with one provider, one record type and a Sync button |
| `saveslot-template.json` | What `slsource` asks, copies, replaces and renames when it creates a project |

`example/` runs as it is: `cd example && flutter run`.

## Creating a project

```sh
slsource create Health --platform flutter
```

It asks which platforms the app builds for: Android and iOS by default, any of the six Flutter supports. Only the chosen platforms' directories are created. Your answers go into every platform's files:

| Answer | Where |
|---|---|
| Application ID (`com.acme.health`) | Android `applicationId` and `namespace`, the Kotlin package, Apple bundle identifiers (iOS, macOS), the Linux application ID |
| Display name | Android label, iOS display name, web title and manifest, the desktop window titles, the app's title |
| Dart package name (`health`) | `pubspec.yaml`, imports, desktop binary and product names |
| Publisher | The manifest, the macOS and Windows copyright |
| Connector ID | The manifest's `id` |

An application ID is segments of letters and digits only: Apple refuses `_` and Android `-`. A display name or publisher may not hold `< > & " ' \ $` or a backtick, which would need escaping in some platform's files.

## Using the SDK

```dart
final sdk = ConnectorClient.builder()
    .setManifest(manifest)            // how the connector describes itself
    .setBaseUrl('https://saveslot.example.com')
    .setCredential(credential)        // a connection credential
    .setProvider(MyProvider())        // declares the slot and its tables
    .build();                         // once; ConnectorClient.instance reaches it anywhere

await sdk.init();                                 // creates the slot when it does not exist, checks it when it does
final result = await sdk.write(records, key: runKey);  // grouped by table; the key makes a retry safe
```

Errors are `SaveslotException`, with the same `code`s as the TypeScript SDK; see its README for the rules. The differences in Dart:

| connector-ts | Dart |
|---|---|
| `ConnectorClient.with()` | `ConnectorClient.instance` (`with` is a reserved word) |
| `ConnectorPlatform.ReactNative` | `ConnectorPlatform.reactNative` (an enum; `.value` is `react_native`) |
| `SlotRecord.fields()` returns an object | returns `Map<String, Object?>`: text, numbers, booleans, null, lists, maps |
| `write(records, { key, task })` | `write(records, key: …, task: …)` |
| `revoke(records, { key, task })` | `revoke(records, key: …, task: …)` |
| `SaveslotError` | `SaveslotException` |
| `setFetch(fetch)` | `setHttpClient(http.Client)` |
| `User-Agent: saveslot-connector-ts/…` | `User-Agent: saveslot-connector-flutter/…` |

**Header values on Android, iOS and desktop.** The default HTTP client there is `dart:io`'s, which sends header values in ASCII only. A task, key or extra header outside ASCII, or a manifest `id` or `version` outside it (they go into `User-Agent`), is refused with `invalid_argument` before anything is sent, when the SDK makes the HTTP client itself; a client you give it is trusted to send what it can. On the web, header values go out as UTF-8, as connector-ts sends them.

### Writing by source key

A table that declares `externalKey` (the fields that identify a record in the system it comes from, e.g. `['origin', 'ride_id']`) is written by that key: the first record with a key adds a row, later ones update that row, and one sent again unchanged records nothing. A change the user made in saveslot is not overwritten. `WriteResult` counts each record once: `created`, `updated`, `unchanged`, `awaiting` (waits for the user), `skipped` (the user revoked the row) or `replayed`. A record lacking a key field, or two records with the same key in one `write`, is `invalid_argument` before anything is sent; at `init`, an existing slot whose table has another key is `schema_mismatch`. Text in a key is compared after Unicode NFC, as the service compares it; Dart's core library has no NFC, so the SDK depends on [`unorm_dart`](https://pub.dev/packages/unorm_dart) for it.

### Revoking by source key

`revoke(records, key: …, task: …)` tells that the source deleted records: one revoke by source key for each record, grouped by table, at most 100 to a write. Each record names its table and its source key's values; other fields are ignored. Only tables that declare a source key can be revoked from. `key` makes a retry safe, as for `write`. `RevokeResult` counts each record once: `revoked` (taken away), `absent` (not there, or already revoked) or `replayed`.

connector-core takes revokes by source key; the service does not yet, and refuses them.

## Checks

```sh
dart test                                  # the SDK's tests
cd example && flutter analyze && flutter test
```

From the repository root, `pnpm check:flutter` runs them.
