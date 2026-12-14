# saveslot-connector-sdks

English · [简体中文](README.zh-CN.md)

SDKs and project templates for writing saveslot **connectors** on platforms other than TypeScript.

A connector is a program that writes into the user's saveslot as a connection, on their behalf: it collects one kind of record from an external system (health data on a phone, photos, call history, an account in some app, …) and stores it in one of the user's **slots**, where every agent the user works with can read it, with its full history.

The TypeScript SDK lives in the saveslot repository: `@fluxvita/saveslot-connector-ts` (`packages/connector-ts`). This repository covers the **other platforms**: it translates connector-ts into SDKs for Android, iOS and Flutter, and gives each platform, React Native included, a project template to start a connector from. A React Native app uses connector-ts itself: it needs no translation.

Like saveslot, it is open source under Apache-2.0, and follows the same workflow and commit conventions; see [Workflow and conventions](#workflow-and-conventions).

> Terms: the saveslot spec's. What product copy calls a "data source" is a `connector` in code, package names and documents, as in connector-ts; slot, table, field and the other terms get no synonyms.

## Status

Working: the CLI (`saveslot-connector`) and the Android, iOS, Flutter and React Native packages create projects that build and run. The Android, iOS and React Native packages are on npm (0.1.0); the Flutter package and the CLI are not yet. Each package is published on its own by the `release` workflow, run by a maintainer once the package's one-time npm setup is done (see [Releasing](CONTRIBUTING.md#releasing)).

Planned and not written yet, though described below where it belongs (each place says so): the specification (`docs/zh-CN/spec/`), the guide (`docs/zh-CN/guide/`), the test vectors (`fixtures/`), the compatibility table, and the saveslot CLI's `source` forward. Until the spec and the vectors exist, each SDK's tests are connector-ts's own test cases, ported.

## What this repository does

In one sentence: **one npm package per platform, holding two things: an SDK, and a template project that depends on it. A developer copies the template into a project of their own with one command (with their project name, package name and so on), while the SDK stays in the npm package and is wired into that project as a read-only dependency.**

- **The template is copied**: once copied and renamed it is the developer's own code, theirs to change.
- **The SDK is referenced, not copied**: the project depends on the SDK by a path under `node_modules/`. The developer cannot change it (a change is overwritten by the next `npm install`), and upgrading it is `npm update`. This is how Capacitor and React Native ship native libraries: they stay in `node_modules/`, and Gradle and Xcode reference them there.
- **In this repository, the template is the demo**: each platform's directory is a project that opens, builds and runs as it is, and its demo app depends on the SDK next to it by a relative path. The whole directory goes into the npm package; when a project is created, the CLI copies the demo out and turns the relative path into a path under `node_modules/`.

| Platform | npm package | The SDK in it (translated from connector-ts) | The template in it (the demo) |
|---|---|---|---|
| Android | `@fluxvita/saveslot-connector-android` | `sdk/`: an Android library, `com.fluxvita.saveslot.connector` | A Gradle project with a minimal app |
| iOS | `@fluxvita/saveslot-connector-ios` | `Package.swift` and `Sources/`: the Swift package `SaveslotConnector` | An Xcode project with a minimal SwiftUI app |
| Flutter | `@fluxvita/saveslot-connector-flutter` | `lib/`: the Dart package `saveslot_connector` | `example/`: a Flutter project for Android, iOS, web, macOS, Windows and Linux |
| React Native | `@fluxvita/saveslot-connector-react-native` | None: the app uses `@fluxvita/saveslot-connector-ts` | `example/`: a standard React Native project, with `ios/` and `android/` |

React Native gets no SDK of its own: connector-ts runs there as it is, so its package holds only the template ([decision record](docs/zh-CN/process/decisions/react-native-template-package.md)).

And one CLI, independent of any platform, that asks the questions, validates the answers, installs the npm package, copies and renames the template, and wires in the SDK:

| Package | Purpose |
|---|---|
| `@fluxvita/saveslot-connector-cli` | The CLI, run as `saveslot-connector`. A forward from the saveslot CLI (`saveslot source …`) is planned |

## Layout

```
saveslot-connector-sdks/
├── README.md  README.zh-CN.md         # English / Chinese (the same two-language convention as saveslot)
├── AGENTS.md                          # Rules for coding agents; the same as CONTRIBUTING
├── CONTRIBUTING.md  CONTRIBUTING.zh-CN.md
├── SECURITY.md  SECURITY.zh-CN.md     # How to report a security issue
├── TRADEMARKS.md  TRADEMARKS.zh-CN.md
├── LICENSE  NOTICE                    # Apache-2.0
├── .github/                           # Issue templates (Bug / Task / Research), the pull request template, CI (workflows/ci.yml): quick checks (title, sign-off, forbidden terms, secrets) and `pnpm check` on Linux, calling package.json scripts; and the release (workflows/release.yml), run by hand
├── .gitleaks.toml                     # Secret scanning
├── .changeset/                        # Version and release notes
├── .nvmrc  biome.json
├── package.json                       # The root project (private, never published): the check, pack and version scripts of each package
├── pnpm-workspace.yaml                # Lists the CLI and the platform packages, each its own npm package
├── scripts/                           # Checks: DCO, pull request title, forbidden terms; the release (release.ts) (doc links: planned)
│
├── docs/zh-CN/
│   ├── spec/                          # (planned) Specification: behavior is defined here, item by item against connector-ts
│   │   ├── 01-api-map.md              #   Each public API of connector-ts: its name and signature on each platform
│   │   ├── 02-behavior.md             #   init / write / retries / idempotency keys / request headers
│   │   ├── 03-errors.md               #   Error codes
│   │   ├── 04-template.md             #   The npm package layout, the saveslot-template.json format, what the CLI does
│   │   └── 05-compatibility.md        #   This repository's versions ↔ connector-ts ↔ the saveslot service
│   ├── guide/                         # (planned) Guide: creating and developing a connector with the CLI
│   └── process/decisions/             # Decision records: why a design is the way it is; incompatible changes are reviewed here first
│
├── fixtures/                          # (planned) Test vectors: an input → the HTTP requests expected, and the result or error
│   ├── schema/*.json                  #   Every SDK's unit tests read these, so the translations stay faithful
│   ├── write/*.json
│   └── errors/*.json
│
├── cli/                               # @fluxvita/saveslot-connector-cli, the command saveslot-connector
│   ├── package.json                   # bin: saveslot-connector
│   └── src/
│       ├── index.ts                   # Commands: create / platforms, and --help
│       ├── create.ts                  # The create flow: questions, staging directory, install, copy, move into place
│       ├── declaration.ts             # Reads and checks saveslot-template.json
│       ├── ui.ts                      # Questions and step lines on a terminal; options and defaults without one
│       ├── validate.ts                # Built-in validation rules (package names, application IDs, display names, …)
│       ├── source.ts                  # --from, and the npm install of the platform package
│       ├── render.ts                  # Copy the template, replace values, rename directories
│       └── args.ts  values.ts  glob.ts  platforms.ts  errors.ts
│
├── android/                           # npm package @fluxvita/saveslot-connector-android
│   ├── package.json                   # Package description; `files` decides what goes into the package
│   ├── saveslot-template.json         # Template declaration: what to ask, how to validate, what to copy and replace
│   ├── settings.gradle.kts            # include(":app", ":saveslot-connector"); the SDK points at sdk/
│   ├── build.gradle.kts  gradle/  gradlew  gradlew.bat
│   ├── sdk/                           # ── SDK (read-only dependency): an Android library ──
│   │   └── src/main/kotlin/com/fluxvita/saveslot/connector/
│   │       ├── ConnectorClient.kt         # builder() / with() / reset() / init() / write()
│   │       ├── ConnectorManifest.kt       # The manifest and ConnectorPlatform
│   │       ├── ConnectorProvider.kt       # defineSchema(SchemaBuilder)
│   │       ├── SchemaBuilder.kt  SlotRecord.kt  SaveslotException.kt
│   │       └── internal/                  # HTTP, retries, idempotency keys, batching (not public)
│   └── app/                           # ── Template (demo): one provider, one record type, one "Sync" button ──
│       └── src/main/kotlin/com/example/demo/
│           ├── DemoProvider.kt  DemoRecord.kt
│           └── MainActivity.kt
│
├── ios/                               # npm package @fluxvita/saveslot-connector-ios
│   ├── package.json
│   ├── saveslot-template.json
│   ├── Package.swift                  # ── SDK (read-only dependency): the Swift package "SaveslotConnector" ──
│   ├── Sources/SaveslotConnector/     #    The Swift translation of connector-ts (async/await)
│   ├── Tests/SaveslotConnectorTests/
│   └── App/                           # ── Template (demo): an Xcode project depending on the SDK as a local Swift package (..) ──
│       ├── Demo.xcodeproj
│       ├── Config/  Project.xcconfig  # every build setting of the app
│       └── Demo/  DemoProvider.swift  DemoRecord.swift  SyncView.swift  DemoApp.swift
│
├── flutter/                           # npm package @fluxvita/saveslot-connector-flutter
│   ├── package.json
│   ├── saveslot-template.json
│   ├── pubspec.yaml  lib/             # ── SDK (read-only dependency): the Dart package "saveslot_connector" ──
│   ├── test/
│   └── example/                       # ── Template (demo): a Flutter project depending on the SDK by path: ../ ──
│       ├── android/  ios/  web/  macos/  windows/  linux/
│       └── lib/  demo_provider.dart  demo_record.dart  main.dart
│
└── react-native/                      # npm package @fluxvita/saveslot-connector-react-native: the template only
    ├── package.json
    ├── saveslot-template.json
    └── example/                       # ── Template (demo): a standard React Native project (ios/, android/), depending on @fluxvita/saveslot-connector-ts from npm ──
        └── App.tsx  DemoProvider.ts  DemoRecord.ts  polyfills.ts  app.json
```

In short:

- **One platform = one npm package of its own = one project that runs.** Open `android/` in Android Studio, `ios/App/Demo.xcodeproj` in Xcode, or run `flutter/example` or `react-native/example`. This is where we work on the SDKs and try them in the demo.
- **The SDK and the template share a package but stay apart.** The SDK is a standard library (an Android library, a Swift package, a Dart package); the template is only its first user. React Native's package has the template only; its SDK is connector-ts. The template holds the business side only: one provider (declaring the slot and its tables), one record type (how one external record maps to a row), one `init` and one `write`. That is exactly what a developer changes after copying it.
- **Spec first.** connector-ts is the reference for behavior; `docs/zh-CN/spec/` writes it down as the specification every platform follows, and `fixtures/` captures it as test vectors that every platform's unit tests read, so that every platform (and TypeScript) sends the same requests for the same input and give the same results and error codes.

## The root: one package.json for every package

The repository root is itself a `package.json` project (the root of the pnpm workspace, `"private": true`, never published). The five packages (`cli/`, `android/`, `ios/`, `flutter/`, `react-native/`) are each an npm package of their own; the root scripts check, pack and version them, **each package on its own**:

```jsonc
// package.json (root, excerpt)
{
  "name": "saveslot-connector-sdks",
  "private": true,                        // the packages are listed in pnpm-workspace.yaml
  "scripts": {
    "check": "...",                       // everything; see "Workflow and conventions"
    "check:cli": "...",
    "check:android": "...",
    "check:ios": "...",
    "check:flutter": "...",
    "check:react-native": "...",

    "pack:android": "node scripts/release.ts pack android dist-packages",   // the .tgz as npm gets it, checked, without publishing
    "pack:ios": "node scripts/release.ts pack ios dist-packages",
    "pack:flutter": "node scripts/release.ts pack flutter dist-packages",
    "pack:react-native": "node scripts/release.ts pack react-native dist-packages",
    "pack:cli": "node scripts/release.ts pack cli dist-packages",

    "version:android": "node scripts/release.ts version android",          // consume changesets: bump the version, write the changelog
    "version:ios": "node scripts/release.ts version ios",
    "version:flutter": "node scripts/release.ts version flutter",
    "version:react-native": "node scripts/release.ts version react-native",
    "version:cli": "node scripts/release.ts version cli",

    "release": "node scripts/release.ts"  // pnpm release smoke <package> <tarball>: the tarball in a clean project
  }
}
```

| Script | What it does |
|---|---|
| `pnpm check:<package>` | Checks one package: the SDK's unit tests and the demo (see "Checks" below for what each platform runs today) |
| `pnpm pack:<package>` | Packs the package with `npm pack` into `dist-packages/`, lists its files and checks them: the README, `LICENSE`, `NOTICE` and every file `files` names are there; no build output, local settings or credentials; a public manifest naming this repository and the package's directory |
| `pnpm release smoke <package> <tarball>` | The tarball in a clean project: a platform package made into a project by the CLI and built; the CLI installed and run |
| `pnpm version:<package>` | Bumps one package: consumes its changesets, changes the version in its `package.json`, writes its changelog |

**Releases are published by the `release` workflow** (`.github/workflows/release.yml`), never from anyone's machine once a package is on npm. A maintainer runs it by hand on `main`, with the package: it refuses a version that is tagged or on npm already and a commit whose `ci` did not pass, packs and checks the package, runs its full check on a runner with its toolchain (macOS for iOS, Linux for the others), checks the tarball in a clean project, and publishes that tarball through npm trusted publishing with provenance (no npm token is stored anywhere), tags the commit `<package>-v<version>` and creates its GitHub Release. Its dry run goes through every step but publishing, tagging and the Release.

Releasing a package, with Android as the example:

1. In everyday pull requests, a change to a package comes with a changeset (`pnpm changeset`) naming the package and the level of the bump.
2. To release Android, a maintainer runs `pnpm version:android` and opens a pull request titled `chore(release): android 0.2.0`. Reviewers see the version and the changelog change.
3. Once it is merged and `ci` has passed on `main`, the maintainer runs the `release` workflow with `android`: a dry run first, then a run that publishes `@fluxvita/saveslot-connector-android@0.2.0` and tags `android-v0.2.0`.
4. When a step fails before publishing, nothing is published and no tag is made; fix it and run it again. A version already on npm is never published twice.

So a version change goes through a pull request and review like any other change, `main` is reached the same way, and each package is still versioned and released on its own. The details, and the setup an npm owner and a repository admin do once, are in [`CONTRIBUTING.md`](CONTRIBUTING.md#releasing).

## What the SDKs translate

Each SDK is an **item-by-item translation** of connector-ts: the public API, behavior and error codes correspond one to one; only the style follows the platform's idiom:

| connector-ts | Android (Kotlin) | iOS (Swift) | Flutter (Dart) |
|---|---|---|---|
| `ConnectorClient.builder()…build()` | A builder of the same name | A builder of the same name | A builder of the same name |
| `ConnectorClient.with()` / `reset()` | Companion object methods of the same names | Static methods of the same names | `ConnectorClient.instance` (`with` is reserved in Dart) / `reset()` |
| `await sdk.init()` (resolves with `{ pending }`) | `suspend fun init(): InitResult` | `func initialize() async throws -> InitResult` | `Future<InitResult> init()` |
| `commonFields` | `object CommonFields` | `enum CommonFields` (static fields) | `abstract final class CommonFields` (static constants) |
| `await sdk.write(records, { key, task })` | `suspend fun write(records, key, task): WriteResult` | `func write(_:key:task:) async throws -> WriteResult` | `Future<WriteResult> write(records, key: …, task: …)` |
| `ConnectorProvider.defineSchema` | `interface ConnectorProvider` | `protocol ConnectorProvider` | `abstract interface class ConnectorProvider` |
| `SlotRecord` (`table()` / `fields()`) | `abstract class SlotRecord` | `protocol SlotRecord` | `abstract class SlotRecord` |
| `SaveslotError` (`code` / `status` / `details` / `written`) | `class SaveslotException` | `struct SaveslotError: Error` | `class SaveslotException` |
| `setFetch(fetch)` | `setHttpClient(OkHttpClient)` | `setSession(URLSession)` | `setHttpClient(http.Client)` |

React Native has no column: a React Native app calls connector-ts itself.

What must behave the same (connector-ts is the reference; to be written into `docs/zh-CN/spec/` and `fixtures/`, and until then held by connector-ts's test cases, ported to each SDK):

- The validation in `build()` and `details.field` of `invalid_config`; the single-instance semantics (`already_built` / `not_built`).
- The steps of `init()`: call `defineSchema` → read the slot → create it in one go if it does not exist → add the declared tables and optional fields it lacks in one draft on its schema version (drafting again on `draft_outdated` or `no_change`, at most 3 times) → compare tables and fields, `schema_mismatch` for a missing required field or another source key. A draft that waits for the user gives `pending`, and `write` / `revoke` refuse its tables with `schema_pending`.
- `labels` on tables and fields (BCP 47 language tags, 1–200 characters, `invalid_schema` otherwise), sent with the draft and sent again without them when the service refuses the key.
- `write()` groups records by table, at most 100 to a write, with the idempotency key `<key>.<table>.<n>` (at most 256 characters), and checks every record before sending anything.
- Retries: after no answer, 429 or 503; 4 by default, 10 at most; `Retry-After` followed up to 60 seconds.
- Request headers: `Authorization`, `User-Agent` (`saveslot-connector-android/<version>` and so on), `X-Task-Id`, `Idempotency-Key`, sent as UTF-8.
- The error codes, and what `written` means.

When connector-ts changes, the spec and the test vectors change first, then the platforms follow; the spec records which connector-ts version it matches.

## Using it

### 1. Create a connector project

```bash
# In this repository: the platform templates beside the CLI
pnpm source create Health --platform android          # or: node cli/src/index.ts create …

# Once published on npm
npx @fluxvita/saveslot-connector-cli create Health --platform android

# Through the saveslot CLI (planned; it only forwards, see "The saveslot CLI" below)
saveslot source create Health --platform android
```

On a terminal, only what has no default is asked: the project name, the platform, the publisher, and any template question without a default. Every other value is shown with its default under one question, "Customize the defaults?"; Yes asks them one by one. A question answered by an option is not asked. With `--yes`, or without a terminal, nothing is asked: options and defaults are taken, and a missing required answer stops the CLI. `saveslot-connector platforms` lists the platforms; `saveslot-connector --help` lists the options.

### 2. What the CLI asks

The common questions first, then the platform's own. Every answer, typed or given as an option, is validated; on a terminal an invalid one is explained and asked again, and without one it stops the CLI with exit code 2.

**Common**

| Question | Argument | Validation | Default |
|---|---|---|---|
| Project name | The first argument: `saveslot-connector create <name>` | Starts with a letter; letters, digits and `-`; at most 50 | None; required |
| Platform | `--platform` | `android` / `ios` / `flutter` / `react-native` | None; required |
| Publisher | `--publisher` | Not empty; none of `< > & " ' \ $` or a backtick | None; required |
| Display name | `--display-name` | Not empty, at most 50; none of those characters; not starting with `@` or `?` | The project name |
| Connector ID | `--connector-id` | Reverse domain, e.g. `com.example.health`: the manifest's `id` | The package name |
| Target directory | `--dir` | Absent or empty | `./<project name>` |
| Template | `--from` | A directory or a `.tgz` (relative to where the command runs), or a version of the platform package | The platform's template beside the CLI in this repository, else its latest version on npm |

**Android**

| Question | Argument | Validation | Default |
|---|---|---|---|
| Package name (applicationId) | `--package` | At least two segments, each starting with a letter, letters, digits and underscores only, no Java or Kotlin keyword | `com.example.<project name>` |
| Minimum SDK | `--min-sdk` | 26 or above (the SDK's minimum) | 26 |
| Target SDK | `--target-sdk` | A whole number | 37 |
| Compile SDK | `--compile-sdk` | A whole number | The target SDK |
| Kotlin | `--kotlin` | A version, e.g. `2.2.10` | 2.2.10 |
| Android Gradle Plugin | `--agp` | A version | The template's (9.5.2) |
| Compose BOM | `--compose-bom` | A BOM version, e.g. `2026.03.00` | The template's |

Every build setting of an Android project is in one file, `gradle/libs.versions.toml`, the template's defaults included (Android versions, Kotlin, the Android Gradle Plugin, Java version, libraries, application ID and version). A value given when the project is created replaces the default there; after that the file is the developer's own, and `npm update` never rewrites it. The SDK module builds with the project's settings, except its minimum Android version: a `minSdk` below 26 fails the build, naming the setting.

**iOS**

| Question | Argument | Validation | Default |
|---|---|---|---|
| Bundle identifier | `--bundle-id` | Letters, digits, `-` and `.`; at least two segments | `com.example.<project name>` |
| Target name | `--target` | A valid Swift identifier | The project name |
| Development team ID | `--team-id` | 10 upper-case letters or digits; may be empty | Empty |
| Minimum iOS version | `--deployment-target` | `16.0` or above (the SDK's minimum) | 16.0 |

Every build setting of an iOS project is in one file, `App/Config/Project.xcconfig` (bundle ID, display name, version, minimum iOS version, Swift version, signing team). As on Android, the values given when the project is created are written there, and after that the file is the developer's own.

**Flutter**

| Question | Argument | Validation | Default |
|---|---|---|---|
| Platforms the app builds for | `--targets` | Some of `android`, `ios`, `web`, `macos`, `windows`, `linux` | `android,ios` |
| Application ID (Android and Apple) | `--package` | At least two segments, each starting with a letter, letters and digits only (Apple refuses `_`, Android `-`) | `com.example.<project name>` |
| Dart package name | `--dart-name` | Lower case letters, digits and `_`; no Dart keyword | The project name in snake case |
| Minimum / target / compile SDK (Android) | `--min-sdk` / `--target-sdk` / `--compile-sdk` | As for Android | 26 / 37 / 37 |

**React Native**

| Question | Argument | Validation | Default |
|---|---|---|---|
| Application ID (Android package and iOS bundle identifier) | `--package` | As for Flutter | `com.example.<project name>` |
| App name (the component registered in JavaScript, the iOS target and Xcode project, the Gradle project) | `--app-name` | A valid Swift identifier | The project name |

The questions are not written into the CLI: they come from the `saveslot-template.json` of each platform package (see below), so adding a platform or a question changes no CLI code.

### 3. What the CLI does

1. Takes the options, and asks the project name, the platform and the publisher when no option gives them.
2. Creates a staging directory beside the target (`.<name>.saveslot-connector-<pid>`) with a minimal `package.json`, and runs `npm install` of the platform package in it: the one `--from` names, else the template beside the CLI, else `@fluxvita/saveslot-connector-<platform>@latest`. The platform package is now a dependency of the project, and the SDK is in `node_modules/`.
3. Reads the package's `saveslot-template.json` and asks its questions as described above.
4. Copies the template from `node_modules/@fluxvita/saveslot-connector-<platform>/` into the staging directory, following `saveslot-template.json`:
   - Only the template is copied; the SDK (`sdk/`, `Sources/`, `lib/`) is not.
   - Build output and the package's own files are left out (`build/`, `DerivedData`, `local.properties`, the package's `package.json` and `saveslot-template.json`).
   - A template with a `package.json` of its own (React Native's) makes it the project's: the platform package was needed only to create the project, and is not kept.
   - Placeholder values are replaced (package name, bundle ID, display name, connector ID, …) and directories renamed (the Kotlin source directory `com/example/demo` → `com/acme/health`).
   - The template's relative path to the SDK becomes a path under `node_modules/` (see "What a created project looks like").
   - The manifest (`ConnectorManifest`) is filled in.
5. Writes `node_modules/` and the template's own lines into `.gitignore`, runs `git init`, moves the staging directory into place, and prints what to do next.

When a step fails, or on Ctrl-C, the staging directory is removed: nothing half-made is left behind, and a directory that was there is not touched.

### 4. What a created project looks like

For Android, `saveslot-connector create Health --platform android --package com.acme.health` gives:

```
Health/
├── package.json             # "dependencies": { "@fluxvita/saveslot-connector-android": "^1.2.0" }
├── node_modules/            # not in git
│   └── @fluxvita/saveslot-connector-android/
│       └── sdk/             # ← the SDK, read-only
├── settings.gradle.kts      # include(":app", ":saveslot-connector")
│                            # project(":saveslot-connector").projectDir =
│                            #     file("node_modules/@fluxvita/saveslot-connector-android/sdk")
├── build.gradle.kts  gradle/  gradlew
└── app/                     # ← copied from the template: the developer's own code
    ├── build.gradle.kts     # implementation(project(":saveslot-connector"))
    └── src/main/kotlin/com/acme/health/
        ├── DemoProvider.kt  DemoRecord.kt  MainActivity.kt
```

How each platform wires the SDK in:

| Platform | In this repository (developing the SDK) | In a created project |
|---|---|---|
| Android | `settings.gradle.kts` points the SDK module at `sdk/` | Points it at `node_modules/@fluxvita/saveslot-connector-android/sdk` |
| iOS | The Xcode project's local Swift package reference is `..` | It is `node_modules/@fluxvita/saveslot-connector-ios` |
| Flutter | `pubspec.yaml` depends on the SDK by `path: ../` | `path: node_modules/@fluxvita/saveslot-connector-flutter` |
| React Native | `example/package.json` depends on `@fluxvita/saveslot-connector-ts` from npm | The same: an ordinary npm dependency |

So:

- **The developer's code** is only what the template copied: the manifest, the provider, the record, the calls.
- **The SDK cannot be changed**: it is in `node_modules/`, not in git, and the next `npm install` restores it. Android Studio and Xcode show it as a dependency module whose source can be read and debugged, but it is not part of the project.
- **Upgrading the SDK** is `npm update @fluxvita/saveslot-connector-<platform>` (for React Native, `npm update @fluxvita/saveslot-connector-ts`) and a rebuild; the template's code is the developer's own by then and is not touched.
- **Run `npm install` before building**: whoever gets the project (or their CI) runs `npm install` before opening Android Studio or Xcode. The CLI's next steps and the template's README both say so.

### 5. Developing a connector

Only the business side changes:

1. **Manifest**: `ConnectorManifest` is filled in; add `logo` and `homepage` as needed.
2. **Provider**: declare the slot and its tables in `defineSchema`.
3. **Record**: how one external record maps to a row.
4. **Calls**: `build()` and `init()` at start-up, `write(records, key)` once records are collected.

The rules (table names, field types, idempotency keys, retries, …) are those of the connector-ts README; each platform's SDK README covers the platform's differences only.

## The template declaration: `saveslot-template.json`

One at the root of each platform package. The CLI reads only this and knows nothing about any platform. An excerpt of Android's:

```json
{
  "platform": "android",
  "displayName": "Android",
  "prompts": [
    {
      "name": "package",
      "flag": "--package",
      "message": "Android package name (applicationId: the app's ID on Android and in app stores)",
      "default": "com.example.{{projectPackage}}",
      "validate": "javaPackage"
    },
    {
      "name": "minSdk",
      "flag": "--min-sdk",
      "message": "Minimum Android version (minSdk), 26 or above",
      "label": "minSdk",
      "default": "26",
      "validate": "^(2[6-9]|[3-9][0-9])$",
      "advanced": true
    }
  ],
  "template": {
    "include": ["app/build.gradle.kts", "app/src/**", "gradle/**", "gradlew", "gradlew.bat", "build.gradle.kts", "settings.gradle.kts", "gradle.properties"],
    "exclude": ["**/build/**", ".gradle/**", ".kotlin/**", "local.properties"]
  },
  "replace": [
    { "files": ["gradle/libs.versions.toml"], "from": "applicationId = \"com.example.demo\"", "to": "applicationId = \"{{package}}\"" },
    { "files": ["gradle/libs.versions.toml"], "from": "minSdk = \"26\"", "to": "minSdk = \"{{minSdk}}\"" }
  ],
  "rename": [
    { "from": "app/src/main/kotlin/com/example/demo", "to": "app/src/main/kotlin/{{packagePath}}" }
  ],
  "gitignore": [".gradle/", ".kotlin/", "build/", "local.properties"],
  "next": ["cd {{dir}}", "Open the project in Android Studio", "Declare your slot in app/src/main/kotlin/{{packagePath}}/DemoProvider.kt"]
}
```

| Field | What it is |
|---|---|
| `platform`, `displayName` | The platform's name, as `--platform` takes it, and as shown |
| `prompts[]` | The platform's questions. `name`: the value's name, used as `{{name}}`. `flag`, `message`. `default`: may use other values; a question without one is required and always asked. `validate`: a built-in rule or a regular expression. `label`: a short name for the summary of defaults. `advanced`: a setting most projects keep (a build tool's version), packed on one line in that summary and asked last. `targets`: asked only when one of these targets is chosen |
| `targets` | Optional: the platforms a project builds for (Flutter's Android, iOS, web, …). `name`, `flag`, `message`, `default`, and `choices[]` with `value`, `label` and the `paths` that belong to the choice. Paths of targets not chosen are not copied, and prompts, replacements and renames that name only such targets do not apply |
| `template` | `root`: the template's directory in the package (the package root by default); `include` and `exclude`: globs. `node_modules/`, `.git/` and `.DS_Store` are never copied |
| `replace[]` | `files` (globs), `from`, `to` (may use values). Done in one pass over each file, the longest text first; what a replacement writes is never searched again; each rule must find its text at least once |
| `rename[]` | `from`, `to` (may use values): paths inside the project, checked as written and once filled in |
| `gitignore` | Lines for the project's `.gitignore`, besides `node_modules/` |
| `next` | The next steps printed at the end (may use values) |

The values a declaration can use: `projectName`; `projectSlug` (lower case, letters and digits, hyphens between); `projectPackage` (letters and digits, a letter first: one package segment); `projectSnake` (snake case: a Dart package name); `platform`; `packageName` (the platform package's npm name); `dir`; `displayName`, `publisher`, `connectorId`; each prompt's `name`, and `packagePath` (the `package` value with `/` for `.`); the targets' `name` (the chosen values, comma-separated).

- `template.include` lists what belongs to the template; everything else (the SDK) is never copied.
- `validate` names one of the CLI's built-in rules (`appId`, `bundleId`, `connectorId`, `dartName`, `displayName`, `javaPackage`, `npmName`, `plainText`, `projectName`, `shortText`, `swiftIdentifier`, `text`) or gives a regular expression. A default without values must pass its own rule.
- The placeholder values in the template are the values the demo really uses (`com.example.demo`), so the template is always a project that builds as it is, with no template-only syntax.
- The CLI's prompts and error messages are in English, as the repository's rules require.

## The saveslot CLI

The `source` commands are **independent of saveslot**: they are implemented and released here (`@fluxvita/saveslot-connector-cli`). saveslot is to add a thin forward (planned; not in saveslot yet):

```
saveslot source <args...>
  ⇒ npx --yes @fluxvita/saveslot-connector-cli@<the version matching this saveslot> <args...>
```

- Arguments are passed on as they are and the exit code is returned as it is; saveslot neither parses nor validates any `source` argument.
- saveslot only chooses a compatible version (so that a new SDK is not paired with an old service), from the compatibility table in the spec.
- Each side releases on its own; the CLI here comes first, and the forward in saveslot can follow.

## Workflow and conventions

The same as saveslot's, with one difference for now: CI has no macOS runner for pull requests, so iOS is checked only on the contributor's machine (see "Checks" below); the release workflow checks it on macOS before publishing it. The details are in [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`AGENTS.md`](AGENTS.md).

**Language**

- Commit messages, pull request titles, code comments, identifiers, log and error messages, and test names are in English.
- The documents are currently authoritative in Chinese (`docs/zh-CN/`); the files at the repository root, such as `README.md`, come in both languages. An English edition of the spec and the guide is to follow.

**Spec first**

- A change in behavior updates `docs/zh-CN/spec/` and `fixtures/` in the same pull request; a change in how readers understand things also updates `docs/zh-CN/guide/`.
- An incompatible change to a public API or to the template declaration starts with a decision record in `docs/zh-CN/process/decisions/`, reviewed before the spec and the code change.
- Only the saveslot spec's terms are used (slot, table, field, connector, …), with no synonyms.

**Commits**

- Conventional Commits, scoped by package or doc area: `feat(android): …`, `fix(cli): …`, `docs(spec): …`, `test(fixtures): …`. Pull request titles likewise, with the type one of `feat`, `fix`, `docs`, `test`, `build`, `ci`, `chore`, `refactor`, `perf`, `revert`, `style` and the scope in lower case; CI checks them.
- Every commit carries a `Signed-off-by` (`git commit -s`, DCO), with a real name and the same email as the commit author; CI checks it. There is no CLA.
- AI tools may be used, but the sign-off is always added by a person; no trailer attributes a change to an AI tool.
- Unrelated changes go in separate commits.

**Merging**

- Changes reach `main` only through pull requests, squash-merged by a maintainer.
- Once a branch is pushed, commits are added at its end, and it stays linear, without merge commits. When it conflicts with `main`, or the checks fail on top of the latest `main`, the author rebases it onto the latest `main`, runs `pnpm check`, pushes with `git push --force-with-lease`, and says so in the pull request (the old head, the new head, how each conflict was resolved).
- To be merged: the pull request's checks (title, sign-off, forbidden terms, secrets, and `pnpm check` on Linux) pass; `pnpm check` and `pnpm terms` pass on the head to be merged (the author runs it locally before pushing and pastes the result in the description, on a machine with Xcode when the change touches iOS); every review thread is resolved, and a maintainer approves.

**Checks**

`pnpm check` checks the TypeScript side; each platform has its own `pnpm check:<platform>`, run on a machine with that platform's toolchain:

| Part | Today | Planned |
|---|---|---|
| `pnpm check` | TypeScript type check, Biome, Vitest: the CLI's unit tests and end-to-end tests against small templates, and the scripts' tests | Doc links, JSON examples. The package contents and a project created from each package are checked by `pnpm pack:<package>` and `pnpm release smoke`, which the release workflow runs |
| `pnpm check:android` | The SDK's unit tests, building the demo | ktlint, the vectors in `fixtures/` |
| `pnpm check:ios` | `swift test`, `xcodebuild` of the demo (needs macOS) | SwiftFormat, the vectors in `fixtures/` |
| `pnpm check:flutter` | `dart pub get`, `dart analyze`, `dart test`, `flutter analyze` and `flutter test` of the demo | The vectors in `fixtures/` |
| `pnpm check:react-native` | `npm ci` and a type check of the demo (connector-ts is tested in the saveslot repository); on macOS, `pnpm check:react-native:ios` also runs `pod install` and builds the iOS app | |

- CI runs `pnpm check` on every pull request and every push to `main`, on Linux, with the quick checks (pull request title, DCO sign-off, forbidden terms, secret scanning). It does not run the platform checks yet. The author runs `pnpm check`, and the `check:<platform>` of every platform the change touches, before pushing, and pastes the result in the pull request.
- `pnpm test:integration` (planned) is to run `init` and `write` of each SDK against a real saveslot service.
- The forbidden-terms check (`pnpm terms`: the term list, when `SAVESLOT_FORBIDDEN_TERMS_B64` is set, and ruling-number references) runs in CI and is run by the author before pushing.

**Never commit** secrets, internal addresses, or personal information unrelated to the project; test data is fictional.

## Versions and releases

How versions and releases work; the compatibility table is not written yet.

- **Each package is versioned and released on its own**: an Android bug fix releases Android only, not iOS or React Native too. Changesets record which packages each change affects and the level of each bump.
- **Compatibility comes from a table, not from equal version numbers**: which connector-ts version and which saveslot service version each version of each platform package corresponds to is to be recorded in `docs/zh-CN/spec/05-compatibility.md` (planned), and the release is then to check that a new version is recorded there. The CLI is to pick the version it installs for each platform from this table.
- **A platform package's version is its SDK's version**: a created project depends on `^<version>` in its `package.json`; `npm update` upgrades only the SDK and leaves the code copied from the template alone. Improvements to the template only reach projects created afterwards.
- **An npm package holds only the SDK's and the template's source**, as each package's `files` in `package.json` decides, with its `LICENSE` and `NOTICE`; `pnpm pack:<package>` checks it, and the release workflow before publishing. The CLI ships its JavaScript build (`cli/dist/`).
- **Released by the `release` workflow**, run by a maintainer; see [The root: one package.json for every package](#the-root-one-packagejson-for-every-package) and [Releasing](CONTRIBUTING.md#releasing).

## Working on this repository

| Task | How |
|---|---|
| Change the Android SDK | Open `android/` in Android Studio, change `sdk/`, try it in `app/` |
| Change the iOS SDK | Open `ios/App/Demo.xcodeproj` in Xcode (or `ios/Package.swift` directly) |
| Change the Flutter SDK | Change `flutter/lib/`, run it in `flutter/example/` |
| Change the React Native template | Change `react-native/example/`; its SDK is connector-ts, changed in the saveslot repository |
| Change the CLI | In `cli/`; `pnpm source create …` uses the platform directories beside it, `--from <directory>` another one |
| Follow connector-ts | Change the spec and `fixtures/` first, then each translated SDK; done when all pass `fixtures/`. Until those exist: port connector-ts's changed test cases to each SDK |

## Current limits

Those of connector-ts, plus one:

- **Connectors on devices need server mode.** Today the saveslot service listens only on a unix socket on the local machine, which an app on a phone cannot reach; connectors on devices wait for server mode (HTTPS and OAuth, P5). Until then, the demos and the integration tests reach a development service, with a credential the developer enters by hand.
- A slot that exists cannot be changed (no table or field can be added).

## Open questions

- [x] Repository and package names: are they final? **Yes**: `saveslot-connector-sdks`, `@fluxvita/saveslot-connector-<platform>`, and `@fluxvita/saveslot-connector-cli` with the command `saveslot-connector` (the CLI was `@fluxvita/source` before its first release, a name that said nothing about saveslot or connectors).
- [x] Does the React Native SDK reuse connector-ts directly, or is it translated item by item too? **Directly**: a React Native app uses connector-ts, and the React Native package holds only the template ([decision record](docs/zh-CN/process/decisions/react-native-template-package.md)).
- [x] Is Flutter wanted (connector-ts's `ConnectorPlatform` already has `Flutter`)? **Yes**: `flutter/`.
- [ ] Does the package ship the SDK as source (built by Gradle or Xcode in place; readable and debuggable) or as built artifacts (AAR / XCFramework; more thoroughly read-only, but packaged for every architecture)? This document assumes source.
- [ ] Should native developers who do not use npm be supported too, by also publishing the SDKs to Maven and as a Swift package, with templates depending on coordinates?
- [ ] What the demos collect: fake data, or one real kind of system data on each platform (such as HealthKit or Health Connect)?

## License

[Apache-2.0](LICENSE).
