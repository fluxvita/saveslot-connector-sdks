# saveslot-connector-sdks

[English](README.md) · 简体中文

saveslot **数据源（connector）** 的多端 SDK 与项目模板。

数据源是一个代表用户、以「连接」身份往 saveslot 里写数据的程序：从某个外部系统（手机上的健康数据、相册、通话记录、某个 App 的账户……）采集一类记录，写进用户的某个 **slot**，用户使用的每个 agent 都能读到它和它的完整历史。

TypeScript 端的 SDK 在 saveslot 主仓库里：`@fluxvita/saveslot-connector-ts`（`packages/connector-ts`）。本仓库负责**其他端**：把 connector-ts 翻译成 Android、iOS、Flutter 的 SDK，并为每一端（包括 React Native）提供一个可以直接复制出去开发的项目模板。React Native 应用直接用 connector-ts，不需要翻译。

本仓库与 saveslot 一样以 Apache-2.0 开源，开发流程与提交规范与 saveslot 相同，见「开发流程与提交规范」。

> 术语：沿用 saveslot 规格的用词。产品文案里的「数据源」在代码、包名和文档里一律写作 `connector`，与 connector-ts 一致；slot、表、字段等术语不另起同义词。

## 状态

能用：CLI（`saveslot-connector`）以及 Android、iOS、Flutter、React Native 四个包创建出来的工程都能编译、运行。Android、iOS、React Native 三个包已发布到 npm（0.1.0），Flutter 包和 CLI 还没有。每个包由 `release` 工作流单独发布，在这个包的 npm 一次性设置做完之后由维护者运行（见[发布](CONTRIBUTING.zh-CN.md#发布)）。

计划中、还没写的部分，下文写到时都会注明：规格（`docs/zh-CN/spec/`）、讲解（`docs/zh-CN/guide/`）、测试向量（`fixtures/`）、兼容对照表、saveslot CLI 的 `source` 转发。在规格和测试向量写出来之前，各端 SDK 的测试是从 connector-ts 自己的测试用例逐条移植的。

## 这个仓库做什么

一句话：**一端一个 npm 包，包里有两样东西：一个 SDK，一个依赖这个 SDK 的模板工程。开发者用一条命令把模板复制成自己的工程（换上项目名、包名等），SDK 则留在 npm 包里，作为只读依赖接进这个工程。**

- **模板是复制出去的**：复制后改名，从此就是开发者自己的代码，随便改。
- **SDK 是引用的，不复制**：工程通过 `node_modules/` 下的路径依赖 SDK，开发者改不到 SDK（改了也会在下次 `npm install` 时被覆盖），升级 SDK 就是 `npm update`。这和 Capacitor、React Native 把原生库放在 `node_modules/` 里由 Gradle / Xcode 直接引用是同一个做法。
- **在本仓库里，模板就是 Demo**：每一端的目录本身是一个能打开、能编译、能跑的工程，Demo App 以相对路径依赖同目录下的 SDK。发布时整个目录进 npm 包；创建工程时，CLI 把 Demo 复制出去，再把「相对路径依赖」改成「`node_modules` 里的路径依赖」。

| 端 | npm 包 | 包里的 SDK（翻译自 connector-ts） | 包里的模板（Demo） |
|---|---|---|---|
| Android | `@fluxvita/saveslot-connector-android` | `sdk/`：Android Library，`com.fluxvita.saveslot.connector` | Gradle 工程 + 最小 App |
| iOS | `@fluxvita/saveslot-connector-ios` | `Package.swift` + `Sources/`：Swift Package `SaveslotConnector` | Xcode 工程 + 最小 SwiftUI App |
| Flutter | `@fluxvita/saveslot-connector-flutter` | `lib/`：Dart 包 `saveslot_connector` | `example/`：Flutter 工程，支持 Android、iOS、Web、macOS、Windows、Linux |
| React Native | `@fluxvita/saveslot-connector-react-native` | 无：应用直接用 `@fluxvita/saveslot-connector-ts` | `example/`：标准 React Native 工程，带 `ios/`、`android/` |

React Native 不另做 SDK：connector-ts 在 React Native 上可以直接运行，所以它的包里只有模板（[决策记录](docs/zh-CN/process/decisions/react-native-template-package.md)）。

再加一个与平台无关的命令行工具，负责「问问题 → 校验 → 安装 npm 包 → 复制模板并改名 → 接上 SDK」：

| 包 | 作用 |
|---|---|
| `@fluxvita/saveslot-connector-cli` | CLI，命令是 `saveslot-connector`。saveslot CLI 转发到它（`saveslot source …`）是计划中的 |

## 仓库结构

```
saveslot-connector-sdks/
├── README.md  README.zh-CN.md         # 英文版 / 中文版（与 saveslot 相同的双语约定）
├── AGENTS.md                          # 给编码 agent 的规则，与 CONTRIBUTING 内容一致
├── CONTRIBUTING.md  CONTRIBUTING.zh-CN.md
├── SECURITY.md  SECURITY.zh-CN.md     # 安全问题的报告方式
├── TRADEMARKS.md  TRADEMARKS.zh-CN.md
├── LICENSE  NOTICE                    # Apache-2.0
├── .github/                           # Issue 模板（Bug / Task / Research）、pull request 模板；CI（workflows/ci.yml）：快检查（标题、签名、禁用词、密钥）与 Linux 上的 `pnpm check`，只调用 package.json 里的脚本；发布（workflows/release.yml），手动运行
├── .gitleaks.toml                     # 密钥扫描
├── .changeset/                        # 版本与发布记录
├── .nvmrc  biome.json
├── package.json                       # 根工程（private，不发布）：各包的检查、打包、升版本脚本
├── pnpm-workspace.yaml                # 列出 cli 与各平台包，每个都是独立的 npm 包
├── scripts/                           # 检查：DCO、pull request 标题、禁用词；发布（release.ts）（文档链接：计划中）
│
├── docs/zh-CN/
│   ├── spec/                          # （计划中）规格：行为在这里定义，与 connector-ts 的行为逐条对应
│   │   ├── 01-api-map.md              #   connector-ts 每个公开 API 在各端的名字与签名
│   │   ├── 02-behavior.md             #   init / write / 重试 / 幂等键 / 请求头
│   │   ├── 03-errors.md               #   错误码对照
│   │   ├── 04-template.md             #   npm 包的布局、saveslot-template.json 的格式、CLI 的行为
│   │   └── 05-compatibility.md        #   本仓库版本 ↔ connector-ts ↔ saveslot 服务
│   ├── guide/                         # （计划中）讲解：怎么用 CLI 创建并开发一个数据源
│   └── process/decisions/             # 决定稿：设计为什么是这样；不兼容改动先在这里评审
│
├── fixtures/                          # （计划中）测试向量：同一份输入 → 期望发出的 HTTP 请求、结果或错误
│   ├── schema/*.json                  #   各端 SDK 的单元测试都读这一份，保证翻译不走样
│   ├── write/*.json
│   └── errors/*.json
│
├── cli/                               # @fluxvita/saveslot-connector-cli，命令 saveslot-connector
│   ├── package.json                   # bin: saveslot-connector
│   └── src/
│       ├── index.ts                   # 命令：create / platforms，以及 --help
│       ├── create.ts                  # 创建流程：提问、临时目录、安装、复制、移到目标位置
│       ├── declaration.ts             # 读取并检查 saveslot-template.json
│       ├── ui.ts                      # 终端里的提问与步骤行；没有终端时用参数和默认值
│       ├── validate.ts                # 内置校验规则（包名、应用 ID、显示名称……）
│       ├── source.ts                  # --from，以及 npm install 平台包
│       ├── render.ts                  # 复制模板、替换占位值、重命名目录
│       └── args.ts  values.ts  glob.ts  platforms.ts  errors.ts
│
├── android/                           # npm 包 @fluxvita/saveslot-connector-android
│   ├── package.json                   # 包描述；files 决定哪些文件进包
│   ├── saveslot-template.json         # 模板声明：要问什么、怎么校验、复制哪些、替换什么
│   ├── settings.gradle.kts            # include(":app", ":saveslot-connector")，SDK 指向 sdk/
│   ├── build.gradle.kts  gradle/  gradlew  gradlew.bat
│   ├── sdk/                           # ── SDK（只读依赖）：Android Library ──
│   │   └── src/main/kotlin/com/fluxvita/saveslot/connector/
│   │       ├── ConnectorClient.kt         # builder() / with() / reset() / init() / write()
│   │       ├── ConnectorManifest.kt       # 清单与 ConnectorPlatform
│   │       ├── ConnectorProvider.kt       # defineSchema(SchemaBuilder)
│   │       ├── SchemaBuilder.kt  SlotRecord.kt  SaveslotException.kt
│   │       └── internal/                  # HTTP、重试、幂等键、分批（不对外）
│   └── app/                           # ── 模板（Demo）：一个 Provider + 一种 Record + 一个「同步」按钮 ──
│       └── src/main/kotlin/com/example/demo/
│           ├── DemoProvider.kt  DemoRecord.kt
│           └── MainActivity.kt
│
├── ios/                               # npm 包 @fluxvita/saveslot-connector-ios
│   ├── package.json
│   ├── saveslot-template.json
│   ├── Package.swift                  # ── SDK（只读依赖）：Swift Package「SaveslotConnector」──
│   ├── Sources/SaveslotConnector/     #    connector-ts 的 Swift 翻译（async/await）
│   ├── Tests/SaveslotConnectorTests/
│   └── App/                           # ── 模板（Demo）：Xcode 工程，以本地 Swift Package（..）依赖 SDK ──
│       ├── Demo.xcodeproj
│       ├── Config/  Project.xcconfig  # App 的全部编译设置
│       └── Demo/  DemoProvider.swift  DemoRecord.swift  SyncView.swift  DemoApp.swift
│
├── flutter/                           # npm 包 @fluxvita/saveslot-connector-flutter
│   ├── package.json
│   ├── saveslot-template.json
│   ├── pubspec.yaml  lib/             # ── SDK（只读依赖）：Dart 包 saveslot_connector ──
│   ├── test/
│   └── example/                       # ── 模板（Demo）：Flutter 工程，以 path: ../ 依赖 SDK ──
│       ├── android/  ios/  web/  macos/  windows/  linux/
│       └── lib/  demo_provider.dart  demo_record.dart  main.dart
│
└── react-native/                      # npm 包 @fluxvita/saveslot-connector-react-native：只有模板
    ├── package.json
    ├── saveslot-template.json
    └── example/                       # ── 模板（Demo）：标准 React Native 工程（ios/、android/），从 npm 依赖 @fluxvita/saveslot-connector-ts ──
        └── App.tsx  DemoProvider.ts  DemoRecord.ts  polyfills.ts  app.json
```

要点：

- **一个平台 = 一个独立的 npm 包 = 一个可运行的工程。** Android 用 Android Studio 打开 `android/`，iOS 用 Xcode 打开 `ios/App/Demo.xcodeproj`，Flutter 和 React Native 分别在 `flutter/example`、`react-native/example` 里运行。我们日常开发 SDK 就在这里改、在 Demo 里验证。
- **SDK 与模板在同一个包里，但分得很清楚。** SDK 是标准的库（Android Library / Swift Package / Dart 包），模板只是它的第一个使用者。React Native 的包里只有模板，它的 SDK 就是 connector-ts。模板只写业务那一侧：一个 Provider（声明 slot 和表）、一种 Record（一条记录怎么映射成一行）、一次 `init` + `write`。这正是开发者复制出去后要改的部分。
- **规格先行。** connector-ts 是行为的标准答案；`docs/zh-CN/spec/` 把它写成各端都遵守的规格，`fixtures/` 把它固化成测试向量，各端单元测试读同一份，保证各端（以及 TS 端）对同样的输入发出同样的请求、给出同样的结果和错误码。

## 根目录：一个 package.json 管所有包

仓库根目录本身是一个 `package.json` 工程（pnpm workspace 的根，`"private": true`，自己不发布）。五个子包（`cli/`、`android/`、`ios/`、`flutter/`、`react-native/`）各是一个独立的 npm 包，根目录的脚本负责检查、打包、升版本，**每个包单独发布**：

```jsonc
// package.json（根目录，节选）
{
  "name": "saveslot-connector-sdks",
  "private": true,                        // 子包列在 pnpm-workspace.yaml 里
  "scripts": {
    "check": "...",                       // 全部检查，见「开发流程与提交规范」
    "check:cli": "...",
    "check:android": "...",
    "check:ios": "...",
    "check:flutter": "...",
    "check:react-native": "...",

    "pack:android": "node scripts/release.ts pack android dist-packages",   // 打出 npm 拿到的那个 .tgz 并检查，不发布
    "pack:ios": "node scripts/release.ts pack ios dist-packages",
    "pack:flutter": "node scripts/release.ts pack flutter dist-packages",
    "pack:react-native": "node scripts/release.ts pack react-native dist-packages",
    "pack:cli": "node scripts/release.ts pack cli dist-packages",

    "version:android": "node scripts/release.ts version android",          // 消费 changeset：升版本、写 CHANGELOG
    "version:ios": "node scripts/release.ts version ios",
    "version:flutter": "node scripts/release.ts version flutter",
    "version:react-native": "node scripts/release.ts version react-native",
    "version:cli": "node scripts/release.ts version cli",

    "release": "node scripts/release.ts"  // pnpm release smoke <包> <tarball>：在干净的工程里检查 tarball
  }
}
```

| 脚本 | 做什么 |
|---|---|
| `pnpm check:<包>` | 检查一个包：SDK 的单元测试与 Demo（各平台目前跑什么，见下文「检查」） |
| `pnpm pack:<包>` | 用 `npm pack` 把包打到 `dist-packages/`，列出包内文件并检查：README、`LICENSE`、`NOTICE` 和 `files` 写到的每个文件都在；没有构建产物、本机设置、凭据；manifest 是公开的，写明本仓库和这个包所在的目录 |
| `pnpm release smoke <包> <tarball>` | 在干净的工程里检查 tarball：平台包由 CLI 创建成工程并编译；CLI 安装后运行 |
| `pnpm version:<包>` | 只升一个包的版本：消费这个包的 changeset，改 `package.json` 的版本、写 CHANGELOG |

**发布由 `release` 工作流完成**（`.github/workflows/release.yml`），包上了 npm 之后不再从任何人的机器上发布。维护者在 `main` 上手动运行它，选要发布的包：版本已经打过 tag 或已经在 npm 上、提交的 `ci` 没有通过，都会拒绝；然后打包并检查，在有这个平台工具链的 runner 上跑这个包的全部检查（iOS 在 macOS 上，其余在 Linux 上），在干净的工程里检查 tarball，再把这个 tarball 通过 npm trusted publishing 带 provenance 发布（任何地方都不存 npm 令牌），给提交打 tag `<包>-v<版本>`，建 GitHub Release。dry run 走完除发布、打 tag、建 Release 之外的全部步骤。

发布一个包的流程（以 Android 为例）：

1. 平时的 pull request 里，改了哪个包就附一份 changeset（`pnpm changeset`），写明影响哪个包、升哪一级。
2. 要发 Android 时，维护者跑 `pnpm version:android`，提一个 pull request，标题 `chore(release): android 0.2.0`。评审看的就是版本号和 CHANGELOG 的改动。
3. 合并进 `main`、`ci` 通过之后，维护者用 `android` 运行 `release` 工作流：先 dry run，再正式运行，发布 `@fluxvita/saveslot-connector-android@0.2.0` 并打 tag `android-v0.2.0`。
4. 在发布之前失败时，什么也不发、不打 tag；修好后重跑即可。已经在 npm 上的版本不会再发一次。

这样版本号的变化和别的改动一样经过 pull request 与评审，进 `main` 的方式不变；每个包仍然独立升版本、独立发布。细节，以及 npm owner 和仓库管理员要做的一次性设置，见 [`CONTRIBUTING.zh-CN.md`](CONTRIBUTING.zh-CN.md#发布)。

## SDK 翻译什么

各端 SDK 是 connector-ts 的**逐项翻译**，公开 API、行为、错误码一一对应，只按平台习惯调整写法：

| connector-ts | Android（Kotlin） | iOS（Swift） | Flutter（Dart） |
|---|---|---|---|
| `ConnectorClient.builder()…build()` | 同名 Builder | 同名 Builder | 同名 Builder |
| `ConnectorClient.with()` / `reset()` | 同名伴生对象方法 | 同名静态方法 | `ConnectorClient.instance`（`with` 是 Dart 保留字）/ `reset()` |
| `await sdk.init()`（结果是 `{ pending }`） | `suspend fun init(): InitResult` | `func initialize() async throws -> InitResult` | `Future<InitResult> init()` |
| `commonFields` | `object CommonFields` | `enum CommonFields`（静态字段） | `abstract final class CommonFields`（静态常量） |
| `await sdk.write(records, { key, task })` | `suspend fun write(records, key, task): WriteResult` | `func write(_:key:task:) async throws -> WriteResult` | `Future<WriteResult> write(records, key: …, task: …)` |
| `ConnectorProvider.defineSchema` | `interface ConnectorProvider` | `protocol ConnectorProvider` | `abstract interface class ConnectorProvider` |
| `SlotRecord`（`table()` / `fields()`） | `abstract class SlotRecord` | `protocol SlotRecord` | `abstract class SlotRecord` |
| `SaveslotError`（`code` / `status` / `details` / `written`） | `class SaveslotException` | `struct SaveslotError: Error` | `class SaveslotException` |
| `setFetch(fetch)` | `setHttpClient(OkHttpClient)` | `setSession(URLSession)` | `setHttpClient(http.Client)` |

React Native 没有单独一列：React Native 应用直接调用 connector-ts。

行为必须一致的部分（以 connector-ts 为准，将写进 `docs/zh-CN/spec/` 与 `fixtures/`；在那之前，靠移植到各端 SDK 的 connector-ts 测试用例保证）：

- `build()` 的配置校验与 `invalid_config` 的 `details.field`；单例语义（`already_built` / `not_built`）。
- `init()` 的几步：调用 `defineSchema` → 读 slot → 不存在则一次建好 → 用一份基于 slot 当前 schema 版本的草稿补上它缺的、声明了的表和可选字段（遇到 `draft_outdated` 或 `no_change` 重新起草，最多 3 次）→ 比对表和字段，缺必填字段或来源键不同就 `schema_mismatch`。草稿要等用户确认时给出 `pending`，`write` / `revoke` 写它的表时以 `schema_pending` 拒绝。
- 表和字段上的 `labels`（BCP 47 语言标签，1–200 个字符，否则 `invalid_schema`），随草稿发送；服务拒绝这个键时去掉它们再发一次。
- `write()` 按表分组、每批最多 100 条、幂等键 `<key>.<table>.<n>`（≤256 字符）、发送前先校验全部记录。
- 重试：无应答、429、503 重试，默认 4 次、上限 10 次；跟随 `Retry-After`，最长等 60 秒。
- 请求头：`Authorization`、`User-Agent`（各端为 `saveslot-connector-android/<版本>` 这类）、`X-Task-Id`、`Idempotency-Key`，UTF-8 发送。
- 错误码表与 `written` 的语义。

connector-ts 发生变化时，先改规格和测试向量，各端再跟进；规格里记录对应的 connector-ts 版本。

## 开发者怎么用

### 1. 创建一个数据源工程

```bash
# 在本仓库里：用 CLI 旁边的各平台模板
pnpm source create Health --platform android          # 或：node cli/src/index.ts create …

# 发布到 npm 之后
npx @fluxvita/saveslot-connector-cli create Health --platform android

# 通过 saveslot CLI（计划中；只是转发，见下文「与 saveslot CLI 的关系」）
saveslot source create Health --platform android
```

在终端里只问没有默认值的问题：项目名称、平台、发布者，以及模板里没有默认值的问题。其余的值连同默认值列在一个问题「Customize the defaults?」下面，选 Yes 再逐个问。参数已经给出的问题不再问。加 `--yes` 或不在终端里运行时什么都不问：用参数和默认值，缺了必填的回答就报错退出。`saveslot-connector platforms` 列出平台，`saveslot-connector --help` 列出参数。

### 2. CLI 会问什么

先问通用的，再按平台问各自需要的。每个回答（手填的和参数给的）都要校验；在终端里不合法就说明原因并重问，没有终端时报错退出，退出码 2。

**通用问题**

| 问题 | 参数 | 校验 | 默认 |
|---|---|---|---|
| 项目名称 | 第一个参数：`saveslot-connector create <名称>` | 字母开头，字母数字和 `-`，≤50 | 无，必填 |
| 平台 | `--platform` | `android` / `ios` / `flutter` / `react-native` | 无，必选 |
| 发布者 | `--publisher` | 非空；不含 `< > & " ' \ $` 和反引号 | 无，必填 |
| 显示名称 | `--display-name` | 非空，≤50；不含上述字符；不以 `@` 或 `?` 开头 | 项目名称 |
| 数据源 ID | `--connector-id` | 反向域名，如 `com.example.health`，即清单的 `id` | 包名 |
| 目标目录 | `--dir` | 不存在或为空 | `./<项目名称>` |
| 模板 | `--from` | 一个目录或 `.tgz`（相对于运行命令的目录），或平台包的一个版本 | 本仓库里 CLI 旁边的平台模板，否则是 npm 上的最新版本 |

**Android**

| 问题 | 参数 | 校验 | 默认 |
|---|---|---|---|
| 包名（applicationId） | `--package` | 至少两段，每段字母开头、只含字母数字下划线，不能是 Java/Kotlin 关键字 | `com.example.<项目名>` |
| 最低 SDK | `--min-sdk` | 不低于 26（SDK 的最低版本） | 26 |
| 目标 SDK | `--target-sdk` | 整数 | 37 |
| 编译 SDK | `--compile-sdk` | 整数 | 同目标 SDK |
| Kotlin | `--kotlin` | 版本号，如 `2.2.10` | 2.2.10 |
| Android Gradle Plugin | `--agp` | 版本号 | 模板的版本（9.5.2） |
| Compose BOM | `--compose-bom` | BOM 版本，如 `2026.03.00` | 模板的版本 |

Android 工程的构建设置都在一个文件里：`gradle/libs.versions.toml`，模板的默认值也在其中（Android 版本、Kotlin、Android Gradle Plugin、Java 版本、依赖库、应用 ID 与版本号）。创建工程时给出的值写进这个文件，替换默认值；之后这个文件归开发者所有，`npm update` 不会改写它。SDK 模块用工程的设置构建，只有最低 Android 版本是它自己的：`minSdk` 低于 26 时构建失败，并指出是哪一项。

**iOS**

| 问题 | 参数 | 校验 | 默认 |
|---|---|---|---|
| Bundle Identifier | `--bundle-id` | 字母数字、`-`、`.`，至少两段 | `com.example.<项目名>` |
| Target 名称 | `--target` | 合法的 Swift 标识符 | 项目名称 |
| 开发团队 ID | `--team-id` | 10 位大写字母数字，可留空 | 空 |
| 最低 iOS 版本 | `--deployment-target` | `16.0` 及以上（SDK 的最低要求） | 16.0 |

iOS 工程的构建设置都在一个文件里：`App/Config/Project.xcconfig`（Bundle ID、显示名称、版本号、最低 iOS 版本、Swift 版本、签名团队）。和 Android 一样，创建时给的值写进这个文件，之后它就是开发者自己的文件。

**Flutter**

| 问题 | 参数 | 校验 | 默认 |
|---|---|---|---|
| App 构建的平台 | `--targets` | `android`、`ios`、`web`、`macos`、`windows`、`linux` 中的若干个 | `android,ios` |
| 应用 ID（Android 与 Apple 共用） | `--package` | 至少两段，每段字母开头、只含字母和数字（Apple 不接受 `_`，Android 不接受 `-`） | `com.example.<项目名>` |
| Dart 包名 | `--dart-name` | 小写字母、数字和 `_`，不能是 Dart 关键字 | 项目名称的蛇形写法 |
| 最低 / 目标 / 编译 SDK（Android） | `--min-sdk` / `--target-sdk` / `--compile-sdk` | 同 Android | 26 / 37 / 37 |

**React Native**

| 问题 | 参数 | 校验 | 默认 |
|---|---|---|---|
| 应用 ID（Android 包名与 iOS Bundle Identifier） | `--package` | 同 Flutter | `com.example.<项目名>` |
| 应用名（JavaScript 里注册的组件名、iOS target 与 Xcode 工程名、Gradle 工程名） | `--app-name` | 合法的 Swift 标识符 | 项目名称 |

问题清单不写死在 CLI 里，而是来自各平台包里的 `saveslot-template.json`（见下文），所以新增平台或给某个平台加问题，都不用改 CLI。

### 3. CLI 做了什么

1. 读取参数；参数没给的话，问项目名称、平台和发布者。
2. 在目标位置旁边建一个临时目录（`.<名称>.saveslot-connector-<pid>`），写一个最小的 `package.json`，在里面 `npm install` 平台包：`--from` 指定的那个，否则是 CLI 旁边的模板，否则是 `@fluxvita/saveslot-connector-<platform>@latest`。平台包从此是这个工程的依赖，SDK 就在 `node_modules/` 里。
3. 读平台包的 `saveslot-template.json`，按上文的方式问它的问题。
4. 按 `saveslot-template.json` 从 `node_modules/@fluxvita/saveslot-connector-<platform>/` 里把模板复制到临时目录：
   - 只复制模板部分，SDK 部分（`sdk/`、`Sources/`、`lib/`）不复制；
   - 排除构建产物和包自己的文件（`build/`、`DerivedData`、`local.properties`、包的 `package.json` 和 `saveslot-template.json`）；
   - 模板自带 `package.json`（React Native 的模板）时，它就是工程的 `package.json`：平台包只在创建工程时用到，创建后不保留；
   - 替换占位值（包名、Bundle ID、显示名称、数据源 ID……），重命名目录（例如 Kotlin 源码目录 `com/example/demo` → `com/acme/health`）；
   - 把模板对 SDK 的相对路径依赖改成 `node_modules` 里的路径（见下文「创建出来的工程长什么样」）；
   - 填好清单（`ConnectorManifest`）。
5. 在 `.gitignore` 里写上 `node_modules/` 和模板自己的几行，`git init`，把临时目录移到目标位置，打印下一步该做什么。

任何一步失败，或按了 Ctrl-C，都会删掉临时目录，不留半成品，原有的目录也不会被动到。

### 4. 创建出来的工程长什么样

以 Android 为例，`saveslot-connector create Health --platform android --package com.acme.health`：

```
Health/
├── package.json             # "dependencies": { "@fluxvita/saveslot-connector-android": "^1.2.0" }
├── node_modules/            # 不进 git
│   └── @fluxvita/saveslot-connector-android/
│       └── sdk/             # ← SDK 在这里，只读
├── settings.gradle.kts      # include(":app", ":saveslot-connector")
│                            # project(":saveslot-connector").projectDir =
│                            #     file("node_modules/@fluxvita/saveslot-connector-android/sdk")
├── build.gradle.kts  gradle/  gradlew
└── app/                     # ← 模板复制出来的，开发者自己的代码
    ├── build.gradle.kts     # implementation(project(":saveslot-connector"))
    └── src/main/kotlin/com/acme/health/
        ├── DemoProvider.kt  DemoRecord.kt  MainActivity.kt
```

各端的接法：

| 端 | 本仓库里（开发 SDK 时） | 创建出来的工程里 |
|---|---|---|
| Android | `settings.gradle.kts` 里 SDK 模块指向 `sdk/` | 指向 `node_modules/@fluxvita/saveslot-connector-android/sdk` |
| iOS | Xcode 工程的本地 Swift Package 引用 `..` | 引用 `node_modules/@fluxvita/saveslot-connector-ios` |
| Flutter | `pubspec.yaml` 以 `path: ../` 依赖 SDK | `path: node_modules/@fluxvita/saveslot-connector-flutter` |
| React Native | `example/package.json` 从 npm 依赖 `@fluxvita/saveslot-connector-ts` | 一样：普通的 npm 依赖 |

于是：

- **开发者的代码**只有模板复制出来的那部分：清单、Provider、Record、调用。
- **SDK 改不了**：它在 `node_modules/` 里，不进 git，下次 `npm install` 就恢复原样。Android Studio / Xcode 里它显示为一个依赖模块，看得到源码、能断点调试，但不属于这个工程。
- **升级 SDK** 就是 `npm update @fluxvita/saveslot-connector-<platform>`（React Native 是 `npm update @fluxvita/saveslot-connector-ts`），然后重新构建；模板代码已经是开发者自己的，不受影响。
- **构建前先 `npm install`**：拿到工程的人（或 CI）先 `npm install` 再打开 Android Studio / Xcode。CLI 打印的下一步和模板里的 README 都写明这一点。

### 5. 开发一个数据源

只改业务那一侧：

1. **清单**：`ConnectorManifest` 已填好，按需补 `logo`、`homepage`。
2. **Provider**：在 `defineSchema` 里声明 slot 和表。
3. **Record**：一条外部记录怎么映射成一行。
4. **调用**：启动时 `build()` + `init()`，采集到数据后 `write(records, key)`。

规则（表名、字段类型、幂等键、重试的约束等）与 connector-ts 的 README 相同，各端 SDK 的 README 只讲平台差异。

## 模板声明：`saveslot-template.json`

每个平台包根目录一份，CLI 只读它，不认识任何具体平台。下面是 Android 那份的节选：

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

| 字段 | 含义 |
|---|---|
| `platform`、`displayName` | 平台名（`--platform` 接受的写法）和显示名 |
| `prompts[]` | 该平台的问题。`name`：值的名字，用作 `{{name}}`。`flag`、`message`。`default`：可以引用其他值；没有默认值的问题是必填的，总会问。`validate`：内置规则名或正则。`label`：在默认值摘要里显示的短名。`advanced`：大多数工程不改的设置（比如构建工具版本），在摘要里合成一行，最后才问。`targets`：只有选了其中某个目标平台时才问 |
| `targets` | 可选：工程要构建的平台（Flutter 的 Android、iOS、Web……）。`name`、`flag`、`message`、`default`，以及 `choices[]`，每项有 `value`、`label` 和属于它的 `paths`。没选的目标平台，它的路径不复制；只针对这些平台的问题、替换、重命名也不生效 |
| `template` | `root`：模板在包里的目录（默认是包的根目录）；`include`、`exclude`：glob。`node_modules/`、`.git/`、`.DS_Store` 永远不复制 |
| `replace[]` | `files`（glob）、`from`、`to`（可以引用值）。每个文件一次性完成所有替换，较长的文本优先；替换写进去的内容不会再被扫描；每条规则至少要找到一处 |
| `rename[]` | `from`、`to`（可以引用值）：工程里的路径，按写法和填值后各检查一次 |
| `gitignore` | 工程 `.gitignore` 里除 `node_modules/` 外要加的行 |
| `next` | 最后打印的下一步（可以引用值） |

声明里能引用的值：`projectName`；`projectSlug`（小写字母数字，中间用连字符）；`projectPackage`（字母数字、字母开头，可作一段包名）；`projectSnake`（蛇形写法，可作 Dart 包名）；`platform`；`packageName`（平台包的 npm 包名）；`dir`；`displayName`、`publisher`、`connectorId`；每个问题的 `name`，以及 `packagePath`（`package` 的值把 `.` 换成 `/`）；目标平台的 `name`（选中的值，逗号分隔）。

- `template.include` 列出哪些属于模板，其余（SDK）一律不复制。
- `validate` 引用 CLI 内置的校验规则（`appId`、`bundleId`、`connectorId`、`dartName`、`displayName`、`javaPackage`、`npmName`、`plainText`、`projectName`、`shortText`、`swiftIdentifier`、`text`），也允许写正则。不引用其他值的默认值，必须通过它自己的规则。
- 模板里的占位值就是 Demo 自己真实使用的值（`com.example.demo`），所以模板永远是一个能直接编译的工程，不需要「模板专用」的语法。
- CLI 的提示与报错文案按仓库规则用英文。

## 与 saveslot CLI 的关系

`source` 这套命令**独立于 saveslot**，实现和发布都在本仓库（`@fluxvita/saveslot-connector-cli`）。saveslot 那边将加一个很薄的转发（计划中，saveslot 里还没有）：

```
saveslot source <args...>
  ⇒ npx --yes @fluxvita/saveslot-connector-cli@<与本 saveslot 版本匹配的版本> <args...>
```

- 参数原样透传，退出码原样返回；saveslot 不解析、不校验任何 `source` 参数。
- saveslot 只负责选一个兼容的版本号（避免新 SDK 配旧服务），对应关系见规格的兼容表。
- 两边各自发版；先有本仓库的 CLI，saveslot 的转发后补上即可。

## 开发流程与提交规范

与 saveslot 相同，目前有一处不同：pull request 的 CI 还没有 macOS runner，iOS 只在作者本机检查（见下文「检查」）；发布工作流在发布前会在 macOS 上检查它。细节写在本仓库的 [`CONTRIBUTING.zh-CN.md`](CONTRIBUTING.zh-CN.md) 与 [`AGENTS.md`](AGENTS.md)：

**语言**

- 提交信息、pull request 标题、代码注释、标识符、日志与报错文案、测试名一律用英文。
- 文档目前以中文版（`docs/zh-CN/`）为准；`README.md` 等仓库根目录的说明文件中英双份。规格与指南的英文版之后补上。

**规格先行**

- 改变行为的改动，在同一个 pull request 里改 `docs/zh-CN/spec/` 和 `fixtures/`；影响读者理解的，同步改 `docs/zh-CN/guide/`。
- 公开 API 或模板声明格式的不兼容改动，先在 `docs/zh-CN/process/decisions/` 提决定稿并通过评审，再改规格与代码。
- 只用 saveslot 规格里的术语（slot、表、字段、connector……），不另起同义词。

**提交**

- Conventional Commits，范围用包或文档区：`feat(android): …`、`fix(cli): …`、`docs(spec): …`、`test(fixtures): …`。pull request 标题同样的写法，类型限 `feat`、`fix`、`docs`、`test`、`build`、`ci`、`chore`、`refactor`、`perf`、`revert`、`style`，范围小写，CI 检查。
- 每个提交带 `Signed-off-by`（`git commit -s`，DCO），签名用真实姓名，邮箱与提交作者一致，CI 检查。不设 CLA。
- 可以借助 AI 工具，但签名永远由人来加；不在提交信息里加把改动归于 AI 工具的署名行。
- 无关的改动拆成不同的提交。

**合并**

- 改动只经 pull request 进 `main`，由维护者 squash 合并。
- 分支推上去之后只在末端追加提交，保持线性，不含合并提交。与 `main` 冲突，或放到最新的 `main` 上检查不过时，由作者把分支变基到最新的 `main`，跑 `pnpm check`，用 `git push --force-with-lease` 推送，并在 pull request 里说明旧的头、新的头与每处冲突的取法。
- 合并条件：pull request 的检查（标题、签名、禁用词、密钥，以及 Linux 上的 `pnpm check`）通过；`pnpm check` 与 `pnpm terms` 在要合并的头上通过（作者推之前本地跑，结果贴进描述；改动涉及 iOS 时要在装有 Xcode 的机器上跑）；评审讨论全部解决，并由一位维护者批准。

**检查**

`pnpm check` 检查 TypeScript 这一侧；各平台有自己的 `pnpm check:<平台>`，在装有该平台工具链的机器上跑：

| 部分 | 目前 | 计划中 |
|---|---|---|
| `pnpm check` | TypeScript 类型检查、Biome、Vitest：CLI 的单元测试和基于小模板的端到端测试，以及各脚本的测试 | 文档链接、JSON 例子。打包内容和从每个包创建出来的工程，由 `pnpm pack:<包>` 与 `pnpm release smoke` 检查，发布工作流会跑它们 |
| `pnpm check:android` | SDK 单元测试、Demo 编译 | ktlint、`fixtures/` 里的测试向量 |
| `pnpm check:ios` | `swift test`、`xcodebuild` 编译 Demo（需要 macOS） | SwiftFormat、`fixtures/` 里的测试向量 |
| `pnpm check:flutter` | `dart pub get`、`dart analyze`、`dart test`、Demo 的 `flutter analyze` 与 `flutter test` | `fixtures/` 里的测试向量 |
| `pnpm check:react-native` | Demo 的 `npm ci` 与类型检查（connector-ts 在 saveslot 仓库里测）；在 macOS 上，`pnpm check:react-native:ios` 还会 `pod install` 并编译 iOS 应用 | |

- CI 在每个 pull request 和每次推到 `main` 时，在 Linux 上跑 `pnpm check` 和快检查（pull request 标题、DCO 签名、禁用词、密钥扫描），还不跑各平台的检查。作者推送前在本机跑 `pnpm check`，以及改动涉及的每个平台的 `check:<平台>`，结果贴进 pull request。
- `pnpm test:integration`（计划中）将对一个真实的 saveslot 服务跑各端 SDK 的 `init` + `write`。
- 禁用词检查（`pnpm terms`：设置了 `SAVESLOT_FORBIDDEN_TERMS_B64` 时查禁用词清单，另外总查裁定编号引用）在 CI 里跑，作者推之前也在本机跑。

**不提交**密钥、内部地址、与项目无关的个人信息；测试数据是虚构的。

## 版本与发布

下面是版本与发布的做法；兼容对照表还没写。

- **每个包独立版本、独立发布**：Android 修了一个 bug 就只发 Android，不必连带 iOS、RN。用 Changesets 记录每个改动影响哪些包、升哪一级版本。
- **兼容性靠对照表，不靠版本号相同**：每个平台包的每个版本对应哪个 connector-ts 版本、需要哪个 saveslot 服务版本，将记在 `docs/zh-CN/spec/05-compatibility.md`（计划中），届时发布会检查新版本已经登记。CLI 将按这张表为每个平台选默认安装的版本。
- **平台包的版本就是 SDK 的版本**：创建出来的工程在 `package.json` 里写 `^<版本>`，`npm update` 只升级 SDK，不动模板复制出来的代码。模板本身的改进只影响之后新建的工程。
- **npm 包里只有 SDK 与模板的源码**，以及 `LICENSE` 和 `NOTICE`，由各自 `package.json` 的 `files` 控制；`pnpm pack:<包>` 检查它，发布工作流在发布前也检查。CLI 发布的是编译出来的 JavaScript（`cli/dist/`）。
- **由 `release` 工作流发布**，维护者运行；流程见「根目录：一个 package.json 管所有包」与[发布](CONTRIBUTING.zh-CN.md#发布)。

## 本仓库的开发

| 要做的事 | 怎么做 |
|---|---|
| 改 Android SDK | Android Studio 打开 `android/`，改 `sdk/`，用 `app/` 验证 |
| 改 iOS SDK | Xcode 打开 `ios/App/Demo.xcodeproj`（或直接打开 `ios/Package.swift`） |
| 改 Flutter SDK | 改 `flutter/lib/`，在 `flutter/example/` 里运行 |
| 改 React Native 模板 | 改 `react-native/example/`；它的 SDK 是 connector-ts，在 saveslot 仓库里改 |
| 改 CLI | 在 `cli/` 下改；`pnpm source create …` 用旁边的各平台目录，`--from <目录>` 用别的目录 |
| 跟进 connector-ts | 先改规格与 `fixtures/`，再改各个翻译出来的 SDK，都通过 `fixtures/` 才算完成。在它们写出来之前：把 connector-ts 改动的测试用例移植到各端 SDK |

## 当前限制

与 connector-ts 相同，并且多一条：

- **设备端数据源依赖 server mode。** 今天的 saveslot 服务只监听本机的 unix socket，手机上的 App 连不到；设备端数据源要等 server mode（HTTPS + OAuth，P5）。在那之前，Demo 和集成测试连开发用的服务地址，凭证由开发者手动填入。
- 已存在的 slot 不能改（不能加表、加字段）。

## 待定事项

- [x] 仓库名与包名是否就这样定。**定了**：`saveslot-connector-sdks`、`@fluxvita/saveslot-connector-<platform>`、`@fluxvita/saveslot-connector-cli` 与命令 `saveslot-connector`（CLI 首次发布前叫 `@fluxvita/source`，这个名字看不出和 saveslot、连接器有关）。
- [x] RN SDK 是否直接复用 connector-ts，还是同样逐项翻译。**直接复用**：React Native 应用直接用 connector-ts，React Native 的包里只有模板（[决策记录](docs/zh-CN/process/decisions/react-native-template-package.md)）。
- [x] 是否要 Flutter（connector-ts 的 `ConnectorPlatform` 里已经有 `Flutter`）。**要**：`flutter/`。
- [ ] SDK 在包里放源码（Gradle / Xcode 现场编译，能看源码、能断点）还是放编译好的产物（AAR / XCFramework，更彻底地只读，但要为每个架构打包）。本文按源码写。
- [ ] 不用 npm 的原生开发者是否也要支持：把 SDK 另外发到 Maven、Swift Package 仓库，模板改成按坐标依赖。
- [ ] Demo 的采集内容：用假数据，还是每端演示一种真实的系统数据（如 HealthKit / Health Connect）。

## 许可证

[Apache-2.0](LICENSE)。
