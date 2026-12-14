# AGENTS.md

Instructions for coding agents working in this repository. The human-facing version is [`CONTRIBUTING.md`](CONTRIBUTING.md); the rules are the same. This file lists what you must know before making changes.

## What the project is

The SDKs for writing saveslot connectors on Android, iOS and Flutter, each published to npm as one package that holds the SDK and a project template; a React Native package that holds only a template, its SDK being connector-ts itself; and the CLI that creates a connector project from such a package. The layout and how the pieces fit are in [`README.md`](README.md).

The TypeScript SDK in the saveslot repository (`@fluxvita/saveslot-connector-ts`) is the reference: the SDKs here translate it API by API and must behave the same way.

## Language

- **Write everything in the repository in English**: commit messages, pull request titles, code comments, identifiers, log and error messages, CLI prompts, test names.
- **The design documents are currently in Chinese** under `docs/zh-CN/` and are authoritative until an English edition is added under `docs/`. Edit the Chinese documents when the spec or guide must change; do not start an English edition unless asked. The files at the repository root (README, CONTRIBUTING, SECURITY, TRADEMARKS) exist in both languages: change both together.

## Where the docs are, and which one wins

| Directory | Contents |
|---|---|
| `docs/zh-CN/spec/` | Specification. **Behavior is defined here**, in step with `@fluxvita/saveslot-connector-ts`. |
| `fixtures/` | Test vectors every SDK's tests read: the spec in executable form. |
| `docs/zh-CN/guide/` | Guide for developers creating a connector. If it disagrees with the spec, the spec wins; fix the guide. |
| `docs/zh-CN/process/decisions/` | Decision records: why a design is the way it is. |

## Rules

- **Spec first.** A change in behavior updates `docs/zh-CN/spec/` and `fixtures/` in the same pull request; changes that affect reader understanding also update `docs/zh-CN/guide/`.
- **Follow the reference.** Do not add behavior the TypeScript SDK does not have, and do not drop behavior it has. When the two disagree, find out which one is right first; if the TypeScript SDK is wrong, it is fixed in the saveslot repository.
- **Incompatible changes to a public API or to the template format** (`saveslot-template.json`) start with a decision record in `docs/zh-CN/process/decisions/` that is reviewed before the spec and code change.
- **Use the spec's terms** (slot, table, field, connector, …). Do not invent synonyms.
- **The SDK and the template are separate.** A template only uses the SDK's public API, and depends on it by a path that the CLI rewrites to `node_modules/`; never make a template reach into the SDK's internals or copy SDK code into it.
- **A template stays a project that builds as it is.** Its placeholder values are the values the demo really uses; do not introduce template-only syntax.
- **Never commit** secrets, internal addresses, or unrelated personal information. Test data is fictional.

## Toolchain

- Node 24.22.1 or later on the 24 line, or 26.12.1 or later (`.nvmrc`), TypeScript strict mode, ESM only; pnpm workspace; Biome; Changesets.
- Android: Kotlin and Gradle. iOS: Swift Package Manager and Xcode. Flutter: Dart and the Flutter SDK. React Native: TypeScript, React Native CLI, CocoaPods (the template only).
- Run `pnpm check` on the head before every push, with the toolchain of every platform the change touches, and put the result in the pull request. Run `pnpm terms` (forbidden terms, ruling-number references) too. CI runs the quick checks (title, sign-off, forbidden terms, secrets) and `pnpm check` on Linux; it runs no platform checks on pull requests and has no macOS runner for them, so iOS is checked only on your machine (the release workflow checks a package on its platform before publishing it).
- Packages are published only by the `release` workflow (`.github/workflows/release.yml`), run by hand on `main` by a maintainer; see [`CONTRIBUTING.md`](CONTRIBUTING.md#releasing). Never run it, and never run `npm publish` or `pnpm publish` without `--dry-run`, unless the person you work for asks you to. Do not change the npm trusted publishers, the GitHub environment `npm` or any registry credential.
- A package's release pull request comes from `pnpm version:<package>` and is titled `chore(release): <package> <version>`. `pnpm pack:<package>` and `pnpm release smoke <package> <tarball>` check a package locally without publishing it.

## Commits

- Conventional Commits, scoped by package or doc area: `feat(android): …`, `fix(cli): …`, `docs(spec): …`.
- Every commit needs a `Signed-off-by` from a person (DCO). The sign-off is that person's certification, not yours: add it (`git commit -s`, with their name and email as the commit author) only when the person you work for has asked you to commit the change on their behalf. Never sign off on your own, and never sign off as a tool.
- Do not add trailers that attribute a commit to an AI tool (such as `Co-authored-by` for an assistant).
- Changes reach `main` only through pull requests, which a maintainer squash-merges. Every pull request targets `main`. Once a branch is pushed, add commits at its end, and keep it linear, without merge commits: a branch that is only behind `main` is rebased by the maintainer when merging, and one with a merge commit cannot be. When the branch conflicts with `main`, or `pnpm check` no longer passes on top of the latest `main`, rebase it onto the latest `main`, run `pnpm check` on that head, push with `git push --force-with-lease`, and say so in the pull request (the old head, the new head, how each conflict was resolved); a pushed branch is rewritten in this case only. The maintainer does not resolve conflicts on a contributor's branch.
- Before pushing to a branch you pushed earlier, check that it still exists on the remote (`git ls-remote origin refs/heads/<branch>`): its pull request may have been merged and the branch deleted, and a push would create it again.
- Split unrelated changes into separate commits. Commit only when asked.

## Tests

- To fix a bug, first write a test that reproduces it; when the bug is a difference from the TypeScript SDK, the test is a new vector in `fixtures/`.
- Do not loosen assertions or change vectors in `fixtures/` to make tests pass.
- Save the full output of a test run to a file before filtering it. Report a failure, even one that did not repeat; do not rerun until green.
