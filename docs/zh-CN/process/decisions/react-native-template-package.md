# 决定：React Native 在这里有一个只装模板的包，SDK 就是 connector-ts

> 2026-11-25 提出，待审。修订 #5 里"React Native 在这里不做包"一条；#5 的另一半不变：不为 React Native 另写 SDK，React Native 应用直接用 connector-ts。

## 1. 改了什么

1. **新增 `react-native/` 包** `@fluxvita/saveslot-connector-react-native`。它只有模板（`example/`，一个标准的 React Native 工程）和模板声明 `saveslot-template.json`，没有 SDK 代码。模板依赖 npm 上的 `@fluxvita/saveslot-connector-ts`，与任何 React Native 应用用它的方式一样。
2. **CLI 新增平台 `react-native`**：`saveslot-connector create <名字> --platform react-native` 生成一个 React Native 连接器工程。
3. **模板声明的语义多一条**（兼容的扩展，已有模板不受影响）：模板根目录自带 `package.json` 时，它就是工程的 `package.json`；平台包只在创建工程时用到，创建后不留在工程的 `node_modules/` 里，CLI 为安装平台包写下的 `package-lock.json` 也不留（模板自带的留下）。

## 2. 为什么

- **#5 的本意保留。** 不翻译 SDK 的理由仍然成立：connector-ts 不依赖 Node 专有的 API，React Native 能直接用，另写一份只会多一份要跟着改的代码。
- **但没有包，就没有模板。** CLI 从平台包里读模板；React Native 没有包，`saveslot-connector create` 就生成不了 React Native 工程，开发者得自己搭工程、自己找出 connector-ts 在 React Native 上缺的运行时 API。Android、iOS、Flutter 都有一个能直接跑的起点，React Native 也该有。
- **包里只放模板，没有第二份 SDK。** 行为仍然只有 connector-ts 一处定义；这个包的版本只随模板变。

## 3. 为什么是标准的 React Native 工程，不用 Expo

模板就是 `npx @react-native-community/cli init` 生成的工程（React Native 0.88），`ios/`、`android/` 原生目录都进模板。

- **标准工程是更底层的一层。** Expo 建在标准 React Native 工程之上，并不是每个 React Native 开发者都用；从标准工程出发，谁都用得上。用 Expo 的开发者照样可以直接装 connector-ts，像模板的 `polyfills.ts` 那样补上 `crypto.randomUUID` 即可。
- **开发者拿到的就是最常见的 React Native 工程。** 命令是 React Native 自己的：`npm run pods`（`pod install`）、`npm run ios`、`npm run android`；iOS 用 Xcode 打开 `.xcworkspace`，Android 用 Android Studio 打开 `android/`。不经过 Expo 的 prebuild，原生目录是什么样就是什么样，改了不会被下一次 prebuild 覆盖。
- **连接器迟早要碰原生代码。** 读 HealthKit、Health Connect 这类数据要改 `Info.plist`、权限、原生模块；原生目录本来就在工程里，直接改即可。
- **代价**：原生目录随 React Native 版本一起维护，升级 React Native 时按官方的 Upgrade Helper 同步；CLI 要改的文件也多了（应用 ID、应用名、显示名分布在 iOS 与 Android 的十几个文件里），这些都写在 `saveslot-template.json` 里。

最初的草稿用 Expo（原生目录由 `npx expo prebuild` 生成，不进模板）；评审时改成标准工程，理由同上。

## 4. connector-ts 在 React Native 上缺什么

在 iOS 模拟器上实测（React Native 0.88，Hermes）：connector-ts 用到的运行时 API 里只缺 `crypto.randomUUID`（没给幂等键时生成一个）；`AbortSignal.timeout`、`String.prototype.isWellFormed`、`TextEncoder`、`Headers`、`URL` 的 `pathname` 都有。模板的 `polyfills.ts` 在缺的时候用 `crypto.getRandomValues`（由 `react-native-get-random-values` 从系统的安全随机源提供）生成 `crypto.randomUUID`，引擎已经有的不动。connector-ts 本身不改。

同一次实测还走通了：建 slot（草稿）、读表、写入（`X-Task-Id` 用中文，按 UTF-8 送达）、同一个键重写算作已写过、连不上时 `unreachable`、无应答时按时限中止。

## 5. 不做什么

- 不在这里另写 React Native SDK，也不包一层 Android、iOS 的原生 SDK。
- 不改 connector-ts。若某个缺口值得在 connector-ts 里解决（例如没有 `crypto.randomUUID` 时自己生成幂等键），在 saveslot 仓库提。

## 6. 重启条件

- connector-ts 在 React Native 上出现补丁补不了的问题，例如依赖了 Node 专有的 API；
- 或者连接器需要原生能力（读 HealthKit、Health Connect），而现有的 React Native 库满足不了：那时再评估在这里提供原生模块。
