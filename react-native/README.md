# @fluxvita/saveslot-connector-react-native

The project template a saveslot connector for React Native starts from. There is no SDK here: a React Native app uses the TypeScript SDK, [`@fluxvita/saveslot-connector-ts`](https://www.npmjs.com/package/@fluxvita/saveslot-connector-ts), directly. Why: [the decision record](../docs/zh-CN/process/decisions/react-native-template-package.md).

The template is a standard React Native project, as `npx @react-native-community/cli init` makes it (React Native 0.88), with its native `ios/` and `android/` directories, and one connector in it: a provider, a record and a screen with a Sync button.

## Create a project

```sh
saveslot-connector create Health --platform react-native --app-name Health
cd Health
npm install
npm run pods          # iOS only: installs the CocoaPods dependencies into ios/
npm run ios           # or: npm run android
```

The CLI asks the application ID (Android package and iOS bundle identifier, the same for both) and the app name (the component registered in JavaScript, the iOS target and Xcode project, the Gradle project; letters, digits and `_`). It writes them, the display name and the connector ID into the project's files and renames the directories that carry them.

## Commands

| Command | What it does |
|---|---|
| `npm install` | Installs the JavaScript dependencies, connector-ts among them |
| `npm run pods` | `pod install` in `ios/`: run it once, and again after adding a library with native code |
| `npm start` | Starts Metro, the JavaScript bundler, for the debug builds |
| `npm run ios` | Builds the iOS app, starts Metro and runs the app on a simulator |
| `npm run ios -- --simulator "iPhone 17"` | The same on a named simulator |
| `npm run ios:device` | The same on a connected iPhone (set the signing team in Xcode first) |
| `npm run android` | Builds the Android app and runs it on an emulator or a connected device |
| `npm run build:ios` | Builds the iOS app for the simulator with `xcodebuild`, without running it |
| `npm run build:android` | Builds the Android debug APK with Gradle, without running it |
| `npm run typecheck` | `tsc --noEmit` |

To open the iOS project in Xcode, open `ios/<app name>.xcworkspace` (not the `.xcodeproj`): it holds the app and its pods.

### What you need

- Node 22.11 or later.
- iOS: macOS with Xcode, and CocoaPods (`brew install cocoapods`). The project also has a `Gemfile` pinning CocoaPods: with Ruby 2.7 or later, `bundle install` then `cd ios && bundle exec pod install` uses that version instead. The Ruby that comes with macOS (2.6) is too old for it.
- Android: Android Studio with an SDK and an emulator, and JDK 17 or later.

## What the template holds

| File | What it is |
|---|---|
| `DemoProvider.ts` | The slot the connector writes to, and its tables. Declare yours here. |
| `DemoRecord.ts` | How one collected thing becomes a row. |
| `App.tsx` | The manifest, and a screen with a Sync button: `init`, then `write`. |
| `polyfills.ts` | `crypto.randomUUID`, which connector-ts uses and React Native lacks. Imported first, by `index.js`. |
| `crypto.d.ts` | The types of the two `crypto` functions used, since React Native's types have no DOM library. |
| `ios/`, `android/` | The native projects, as React Native's template makes them. Change them as in any React Native app. |

Debug builds may reach a development service over plain `http`: on iOS the local network (`NSAllowsLocalNetworking`, in React Native's `Info.plist`), on Android any address (React Native's debug manifest). The iOS simulator reaches the Mac as `localhost`; the Android emulator reaches it as `10.0.2.2`.

## What connector-ts needs from React Native

Of the runtime APIs connector-ts uses, React Native 0.88's JavaScript engine (Hermes) lacks only `crypto.randomUUID`, which makes the idempotency key of a write given none. `polyfills.ts` makes it from `crypto.getRandomValues`, which [`react-native-get-random-values`](https://github.com/LinusU/react-native-get-random-values) provides from the platform's secure random source, and installs it only when missing. Keep it imported first if you restructure the app.

## Work on the template

```sh
cd example
npm install
npm run typecheck
npm run pods
npm run ios
```

From the repository root, `pnpm check:react-native` installs and type-checks the template (it runs on Linux, in CI), and `pnpm check:react-native:ios` also installs the pods and builds the iOS app (macOS with Xcode).
