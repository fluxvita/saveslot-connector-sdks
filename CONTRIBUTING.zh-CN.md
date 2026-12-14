# 参与贡献

[English](CONTRIBUTING.md) · 简体中文

这里只列要点。仓库的结构、各个包怎么构建与发布、怎么从模板创建工程，见 [README](README.zh-CN.md)。

## 流程

1. 从主分支拉一个分支。没有向仓库推分支的权限时，先 fork，在自己的 fork 里拉分支。
2. 向 `main` 提 pull request（用了 fork 就从 fork 提），按模板填写。标题用 conventional commits 写法，它就是 squash 之后那个提交的标题；CI 会检查标题（类型限 `feat`、`fix`、`docs`、`test`、`build`、`ci`、`chore`、`refactor`、`perf`、`revert`、`style`，范围用小写）。
3. 分支推上去之后只在末端追加提交，审过的提交保持原样；分支保持线性，不含合并提交。分支只是落后于 `main` 时不用处理，维护者在合并时变基。与 `main` 有冲突，或者放到最新的 `main` 上 `pnpm check` 不再通过时，由你把分支变基到最新的 `main`，在那个头上跑 `pnpm check`，用 `git push --force-with-lease` 推送，并在 pull request 里说明（旧的头、新的头、每处冲突的取法）。维护者不替作者在分支上解冲突。
4. 合并的条件：pull request 的检查（快检查：标题、签名、禁用词、密钥；以及 Linux 上的 `pnpm check`）通过；`pnpm check` 与 `pnpm terms` 在要合并的头上通过（你在推之前跑，把结果贴进描述，改动涉及 iOS 时要在装有 Xcode 的机器上跑；维护者视改动的风险在合并前于最终的头上再跑一遍）；评审讨论全部解决，并由一位维护者批准。
5. 由维护者 squash 合并。

## 约定

- **语言**：提交信息、pull request 标题、代码注释、标识符、日志与报错文案、CLI 的提示、测试名一律用英文。文档目前以中文版（`docs/zh-CN/`）为准；规格与指南的英文版之后补上，放在 `docs/` 下不带语言标记的位置。仓库根目录的说明文件（README、CONTRIBUTING、SECURITY、TRADEMARKS）中英双份。
- **提交信息**用 conventional commits，范围用包或文档区（`feat(android): …`、`fix(cli): …`、`docs(spec): …`、`test(fixtures): …`）。
- **每个提交带 `Signed-off-by`**（`git commit -s`）。这是 DCO（Developer Certificate of Origin）：表示你有权按本项目的许可证提交这段内容。本项目不设 CLA。签名用真实姓名，邮箱与提交作者的邮箱相同；CI 会检查签名与作者是否一致。
- **借助 AI 完成的贡献**：可以用 AI 工具。签名永远由人来加，不由工具加；签名的人对改动负责，如同亲手写的一样：读过、理解，并且有权按本项目的许可证提交。不要在提交信息里加把改动归于 AI 工具的署名行，签名已经说明谁负责。
- **规格先行**。行为以 saveslot 仓库里的 TypeScript SDK（`@fluxvita/saveslot-connector-ts`）为准。改变行为的改动，在同一个 pull request 里改 `docs/zh-CN/spec/` 与 `fixtures/`；影响读者理解的，同步改 `docs/zh-CN/guide/`。公开 API 或模板声明格式的不兼容改动，先在 `docs/zh-CN/process/decisions/` 提一份决定稿并通过评审，再改规格与代码。
- **用规格的术语**（slot、表、字段、connector……），不另起同义词。
- **Changesets**：改了某个包发布出去的内容，就附一份 changeset（`pnpm changeset`），写明是哪个包、升哪一级。每个包独立升版本、独立发布，所以一份 changeset 只写一个包；改了两个包就附两份。
- **不提交**密钥、内部地址、与项目无关的个人信息；测试数据是虚构的。
- 在要推的头上本地跑 `pnpm check`，结果贴进 pull request。CI 在 Linux 上跑快检查和 `pnpm check`，不跑各平台的检查；涉及某个平台的改动，必须在装有那个平台工具链的机器上检查过（iOS 要 Xcode）。

## 跑检查

`pnpm check` 跑类型检查、Biome 和测试（CLI 的与检查脚本的）；`pnpm check:<包>` 跑一个包的检查。`pnpm test:integration` 还在计划中（见 README 的「状态」）。

- `pnpm terms` 检查禁用词与裁定编号引用。CI 也跑它，但推之前自己先跑；只有设置了 `SAVESLOT_FORBIDDEN_TERMS_B64` 时才检查禁用词清单（清单不在仓库里），裁定编号引用总会检查。
- `pnpm check` 检查全部；`pnpm check:<包>`（`cli`、`android`、`ios`、`flutter`、`react-native`）只检查一个包。
- 本机缺某个平台的工具链（Android SDK 与 JDK、Xcode、Flutter、React Native 用的 Node）时，那一端跳过，输出里会写明。改了某一端的 pull request，必须在装有那一端工具链的机器上检查过。
- `pnpm test:integration` 对一个真实的 saveslot 服务跑各端 SDK 的 `init` 与 `write`。改动涉及请求、重试或幂等键时跑它。

## 发布

每个包（`cli`、`android`、`ios`、`flutter`、`react-native`）独立升版本、独立发布，从 `main` 发，由 `release` 工作流（`.github/workflows/release.yml`）完成，维护者手动触发。除了每个包的第一个版本（见下文「一次性设置」），不从任何人的机器上发布。编码 Agent 不运行这个工作流，除非它为之工作的人明确要求。

1. **升版本。** `pnpm version:<包>` 只对这一个包跑 `changeset version`：消费这个包的 changeset，升版本，写它的 `CHANGELOG.md`；别的包的 changeset 留给它们自己的发布（所以一份 changeset 只写一个包）。`.changeset/pre.json` 存在时拒绝执行。把结果提成 pull request，标题 `chore(release): <包> <版本>`（例如 `chore(release): android 0.1.0`）。兼容对照表（`docs/zh-CN/spec/05-compatibility.md`）还在计划中，在它写出来之前，没有任何步骤登记或检查它。
2. **发布。** 这个 pull request 合并、并且 `ci` 在这个提交推到 `main` 时通过之后，在 `main` 上运行工作流（Actions → release → Run workflow），选要发布的包。「Dry run」默认勾选：走完除发布、打 tag、建 GitHub Release 之外的全部步骤。取消勾选再跑一次才会发布。工作流会：
   - 不在 `main` 上、版本已经打过 tag（`<包>-v<版本>`）或已经在 npm 上、这个提交推到 `main` 时 `ci` 没有通过，任一情况都拒绝；
   - 用 `npm pack` 打包（它会保留 React Native 模板的 `package-lock.json`；CLI 的 `prepack` 先把它编译到 `cli/dist/`，因为 Node 不运行 `node_modules/` 里的 TypeScript），并检查 tarball：`package.json`、README、`LICENSE`、`NOTICE` 和 `files` 写到的每个文件都在；没有构建产物、本机设置和凭据；manifest 是公开的、Apache-2.0、写明本仓库和这个包所在的目录（npm 会拿它和 provenance 比对）；
   - 跑这个包的全部检查，`pnpm check` 与 `pnpm check:<包>`：`ios` 在 macOS 上，其余在 Linux 上；
   - 在一个干净的工程里检查 tarball：平台包由 CLI 创建成工程并编译（Android `assembleDebug`，iOS 用 `xcodebuild` 编译模拟器版本，Flutter `flutter analyze` 与 `flutter test`，React Native `npm ci` 与类型检查）；CLI 从 tarball 安装后运行（`--version`、`platforms`、`create`）。React Native 模板的原生编译不在这里跑：发布 `react-native` 之前，在 Mac 上跑 `pnpm check:react-native:ios`，再提发布用的 pull request；
   - 用 `pnpm publish` 把同一个 tarball 通过 npm trusted publishing 发布，带 provenance，dist-tag 为 `latest`，预发布版本（`<版本>-rc.<n>`）为 `next`；给这个提交打 tag `<包>-v<版本>`；为这个 tag 建 GitHub Release，标题 `<包> <版本>`，正文是这个版本的 CHANGELOG 条目。只有这最后一个 job 在 GitHub 环境 `npm` 里运行、能拿到 OIDC 令牌；跑各包构建工具和依赖的检查拿不到。
3. **发布之后**，看一眼 `npm dist-tag ls <npm 包名>`。在发布之前失败的运行什么也没发：修好原因再跑。在发布之后（打 tag 或建 Release 时）失败的，手动补完：在同一个提交上推 tag `<包>-v<版本>`，按工作流的做法建 Release（`pnpm release notes <包> <dist-tag>` 输出正文）。已经在 npm 上的版本不会再发一次。

同样的步骤可以在本机跑，只是不发布：`pnpm pack:<包>` 把 tarball 打到 `dist-packages/` 并检查，`pnpm release smoke <包> dist-packages/<tarball>` 用它创建工程并编译（本机没有那一端的工具链时加 `--no-build`）。

### 一次性设置

任何地方都不存 npm 令牌：仓库里、仓库的 secrets 里、工作流里都没有。pnpm（12.12.1 及以上）用发布 job 的 OIDC 令牌换一个只对所发布的那个包有效的短期令牌。为此，有下列权限的人做一次以下设置；其他人和 Agent 都不改这些设置。

1. **GitHub 环境 `npm`**（仓库管理员）：Settings → Environments → New environment，名为 `npm`；「Deployment branches and tags」选「Selected branches and tags」，添加规则 `main`。要在工作流第一次发布之前建好：运行时引用一个还不存在的环境，会自动建出一个没有这条规则的环境。可以加 Required reviewers，那样每次发布都要等一位批准。
2. **npm 上的每个包**（`@fluxvita` scope 的 owner），在这个包第一次发布前不久：
   1. **第一次发布**，在这个包还不在 npm 上时（npm 只能给已经存在的包设置 trusted publisher）：在最新、干净的 `main` 上、发布用的那个提交上，跑 `pnpm check` 与 `pnpm check:<包>`，再跑 `pnpm pack:<包>` 和 `pnpm release smoke <包> dist-packages/<tarball>`；用开启了两步验证的 npm 账号，以 `pnpm publish dist-packages/<tarball> --tag latest` 发布这个 tarball（这个版本没有 provenance）。推 tag `<包>-v<版本>`，按工作流的做法建 GitHub Release。
   2. **Trusted publisher**：在 npmjs.com 这个包的 Settings → Trusted publishing → GitHub Actions 里填：organization `fluxvita`，repository `saveslot-connector-sdks`，workflow filename `release.yml`，environment `npm`。之后的每个版本都走工作流。
   3. **发布权限**：工作流发布过一个版本之后，把这个包的 publishing access 设为「Require two-factor authentication and disallow tokens」。

这些包是 `@fluxvita/saveslot-connector-cli`（`cli`）、`@fluxvita/saveslot-connector-android`、`@fluxvita/saveslot-connector-ios`、`@fluxvita/saveslot-connector-flutter` 和 `@fluxvita/saveslot-connector-react-native`。

## 在哪讨论

- 缺陷、任务与调研：Issues，选对应的模板。
- 提问与设计讨论：在 [Discussions](https://github.com/fluxvita/saveslot-connector-sdks/discussions) 里提，或在相关 pull request 的讨论里提。
- 安全问题：见 [`SECURITY.zh-CN.md`](SECURITY.zh-CN.md)，不要公开提 Issue。

## 许可证

贡献的内容按 [Apache-2.0](LICENSE) 授权。
