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
- **Changesets**：改了某个包发布出去的内容，就附一份 changeset（`pnpm changeset`），写明是哪个包、升哪一级。每个包独立升版本、独立发布。
- **不提交**密钥、内部地址、与项目无关的个人信息；测试数据是虚构的。
- 在要推的头上本地跑 `pnpm check`，结果贴进 pull request。CI 在 Linux 上跑快检查和 `pnpm check`，不跑各平台的检查；涉及某个平台的改动，必须在装有那个平台工具链的机器上检查过（iOS 要 Xcode）。

## 跑检查

`pnpm check` 跑类型检查、Biome 和测试（CLI 的与检查脚本的）；`pnpm check:<包>` 跑一个平台的检查。`pnpm test:integration` 和下面的发布脚本还在计划中（见 README 的「状态」）。

- `pnpm terms` 检查禁用词与裁定编号引用。CI 也跑它，但推之前自己先跑；只有设置了 `SAVESLOT_FORBIDDEN_TERMS_B64` 时才检查禁用词清单（清单不在仓库里），裁定编号引用总会检查。
- `pnpm check` 检查全部；`pnpm check:<包>`（`cli`、`android`、`ios`、`flutter`、`react-native`）只检查一个包。
- 本机缺某个平台的工具链（Android SDK 与 JDK、Xcode、Flutter、React Native 用的 Node）时，那一端跳过，输出里会写明。改了某一端的 pull request，必须在装有那一端工具链的机器上检查过。
- `pnpm test:integration` 对一个真实的 saveslot 服务跑各端 SDK 的 `init` 与 `write`。改动涉及请求、重试或幂等键时跑它。

## 发布

发布由维护者在自己的机器上执行，不经 CI：

1. `pnpm version:<包>`：消费这个包的 changeset，升版本、写 CHANGELOG、登记兼容表。为它提一个 pull request，标题 `chore(release): <包> <版本>`。
2. 合并之后，在最新且干净的 `main` 上跑 `pnpm release:<包>`（或 `pnpm release`，发布所有版本还不在 npm 上的包）。不满足这些条件时脚本拒绝执行；它会跑这个包的全部检查（不允许跳过任何平台）、打包并校验、用维护者自己的 npm 账号发布、打 tag。
3. `--dry-run` 走完除发布与打 tag 之外的全部步骤。

## 在哪讨论

- 缺陷、任务与调研：Issues，选对应的模板。
- 提问与设计讨论：在 [Discussions](https://github.com/fluxvita/saveslot-connector-sdks/discussions) 里提，或在相关 pull request 的讨论里提。
- 安全问题：见 [`SECURITY.zh-CN.md`](SECURITY.zh-CN.md)，不要公开提 Issue。

## 许可证

贡献的内容按 [Apache-2.0](LICENSE) 授权。
