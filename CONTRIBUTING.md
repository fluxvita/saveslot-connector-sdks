# Contributing

English · [简体中文](CONTRIBUTING.zh-CN.md)

This page lists the essentials. The layout of the repository, how the packages are built and released, and how a project is created from a template are described in the [README](README.md).

## Workflow

1. Create a branch from `main`. If you cannot push branches to the repository, fork it and create the branch in your fork.
2. Open a pull request against `main` (from your fork, if you used one) and fill in the template. Its title is a Conventional Commit and becomes the squash commit's subject; CI checks the title (`feat`, `fix`, `docs`, `test`, `build`, `ci`, `chore`, `refactor`, `perf`, `revert`, `style`; scope in lower case).
3. Once the branch is pushed, add commits at its end, so that what was reviewed stays as it was, and keep it linear, without merge commits. A branch that is only behind `main` needs nothing from you: the maintainer rebases it when merging. When it conflicts with `main`, or `pnpm check` no longer passes on top of the latest `main`, rebase it onto the latest `main` yourself, run `pnpm check` on that head, push with `git push --force-with-lease`, and say in the pull request what you did (the old head, the new head, how each conflict was resolved). The maintainer does not resolve conflicts on your branch.
4. To be merged, the pull request's checks (quick checks: title, sign-off, forbidden terms, secrets; and `pnpm check` on Linux) must pass, `pnpm check` and `pnpm terms` must pass on the head (you run it before pushing and paste the result in the description, on a machine with Xcode when the change touches iOS; the maintainer may run it again on the head to be merged, depending on the risk of the change), every review thread must be resolved, and a maintainer must approve it.
5. A maintainer merges it with squash.

## Conventions

- **Language.** Commit messages, pull request titles, code comments, identifiers, log and error messages, CLI prompts and test names are written in English. The design documents are currently authoritative in Chinese (`docs/zh-CN/`); an English edition of the spec and the guide will be added under `docs/`. The files at the root of the repository (README, CONTRIBUTING, SECURITY, TRADEMARKS) come in both languages.
- **Commit messages** follow [Conventional Commits](https://www.conventionalcommits.org/), scoped by package or doc area: `feat(android): …`, `fix(cli): …`, `docs(spec): …`, `test(fixtures): …`.
- **Sign off every commit** (`git commit -s`). This is the [Developer Certificate of Origin](https://developercertificate.org/) (DCO): it certifies that you have the right to submit the change under the project license. There is no CLA. Sign off with your real name and the same email as the commit author; CI checks that the sign-off matches the author.
- **AI-assisted contributions.** You may use AI tools. The sign-off is always made by a person, never by a tool, and that person is responsible for the change as if they had written it: they have reviewed it, understand it, and have the right to submit it under the project license. Do not add trailers that attribute the change to an AI tool; the sign-off says who is responsible.
- **Spec first.** The TypeScript SDK in the saveslot repository (`@fluxvita/saveslot-connector-ts`) is the reference for behavior. A change in behavior updates the spec (`docs/zh-CN/spec/`) and the test vectors (`fixtures/`) in the same pull request; changes that affect how readers understand the SDKs or the CLI also update the guide (`docs/zh-CN/guide/`). Incompatible changes to a public API or to the template format start with a decision record in `docs/zh-CN/process/decisions/` that is reviewed before the spec and code change.
- **Use the spec's terms** (slot, table, field, connector, …); do not invent synonyms.
- **Changesets.** A change to what a package publishes comes with a changeset (`pnpm changeset`) naming the package and the level of the version bump. Each package is versioned and released on its own, so a changeset names one package; a change to two packages comes with two changesets.
- **Never commit** secrets, internal addresses, or personal information unrelated to the project. Test data is fictional.
- Run `pnpm check` locally on the head you push and paste the result in the pull request. CI runs the quick checks and `pnpm check` on Linux, not the platform checks; a change that touches a platform must be checked on a machine with that platform's toolchain (Xcode for iOS).

## Running the checks

`pnpm check` runs the type check, Biome and the tests (the CLI's and the check scripts'); `pnpm check:<package>` runs one package's checks. `pnpm test:integration` is planned (see "Status" in the README).

- `pnpm terms` checks for forbidden terms and ruling-number references. CI runs it too, but run it before pushing; it checks the term list only when `SAVESLOT_FORBIDDEN_TERMS_B64` is set (the list is not in the repository), and ruling-number references always.
- `pnpm check` checks everything; `pnpm check:<package>` (`cli`, `android`, `ios`, `flutter`, `react-native`) checks one package.
- A platform whose toolchain is missing on your machine (Android SDK and JDK, Xcode, Flutter, Node for React Native) is skipped, and the output says so. A pull request that touches a platform must be checked on a machine with that platform's toolchain.
- `pnpm test:integration` runs `init` and `write` of each SDK against a real saveslot service. Run it when a change touches requests, retries or idempotency keys.

## Releasing

Each package (`cli`, `android`, `ios`, `flutter`, `react-native`) is versioned and released on its own, from `main`, by the `release` workflow (`.github/workflows/release.yml`), which a maintainer runs by hand. Nothing is published from anyone's machine, except a package's very first version (see "One-time setup" below). A coding agent never runs the workflow unless the person it works for asks it to.

1. **Version.** `pnpm version:<package>` runs `changeset version` for that package alone: it consumes the package's changesets, bumps its version and writes its `CHANGELOG.md`, and leaves the other packages' changesets for their own release (so a changeset names one package). It refuses while `.changeset/pre.json` exists. Open a pull request with the result, titled `chore(release): <package> <version>` (for example `chore(release): android 0.1.0`). The compatibility table (`docs/zh-CN/spec/05-compatibility.md`) is planned; until it exists, nothing records or checks it.
2. **Release.** Once that pull request is merged and `ci` has passed on the commit's push to `main`, run the workflow on `main` (Actions → release → Run workflow) with the package. "Dry run" is checked by default: the run goes through every step but publishing, tagging and the GitHub Release. Run it again with "Dry run" unchecked to publish. The workflow:
   - refuses to run off `main`, for a version already tagged (`<package>-v<version>`) or already on npm, and on a commit whose `ci` did not pass on its push to `main`;
   - packs the package with `npm pack` (which keeps the React Native template's `package-lock.json`; the CLI's `prepack` builds it into `cli/dist/`, since Node runs no TypeScript from `node_modules/`) and checks the tarball: `package.json`, the README, `LICENSE`, `NOTICE` and every file `files` names are in it; no build output, local settings or credentials are; its manifest is public, Apache-2.0, and names this repository and the package's directory (npm compares them with the provenance);
   - runs the package's full check, `pnpm check` and `pnpm check:<package>`, on macOS for `ios` and on Linux for the others;
   - checks the tarball in a clean project: a platform package is made into a project by the CLI and built (Android `assembleDebug`, iOS `xcodebuild` for the simulator, Flutter `flutter analyze` and `flutter test`, React Native `npm ci` and its type check); the CLI is installed from the tarball and run (`--version`, `platforms`, `create`). The React Native template's native builds are not run there: run `pnpm check:react-native:ios` on a Mac before opening the release pull request of `react-native`;
   - publishes that same tarball with `pnpm publish` through npm trusted publishing, with provenance, under the dist-tag `latest`, or `next` for a prerelease (`<version>-rc.<n>`); tags the commit `<package>-v<version>`; and creates the GitHub Release of that tag, titled `<package> <version>`, with the version's changelog entries as its notes. Only this last job runs in the GitHub environment `npm` and can obtain an OIDC token; the checks, which run the packages' build tools and dependencies, cannot.
3. **Afterwards**, check `npm dist-tag ls <npm name>`. A run that failed before publishing published nothing: fix the cause and run it again. One that failed after publishing (at the tag or the Release) is finished by hand: push the tag `<package>-v<version>` on the same commit and create its Release as the workflow does (`pnpm release notes <package> <dist-tag>` prints the notes). A version on npm is never published again.

The same steps run locally, without publishing: `pnpm pack:<package>` packs and checks the tarball into `dist-packages/`, and `pnpm release smoke <package> dist-packages/<tarball>` creates and builds the project from it (`--no-build` on a machine without the platform's toolchain).

### One-time setup

No npm token is stored anywhere: not in the repository, not in its secrets, not in the workflow. pnpm (12.12.1 or later) trades the publish job's OIDC token for a short-lived token of the one package it publishes. For that, someone with the rights below does the following once; nobody else, and no agent, changes these settings.

1. **The GitHub environment `npm`** (a repository admin): Settings → Environments → New environment `npm`; under "Deployment branches and tags" choose "Selected branches and tags" and add the rule `main`. Create it before the workflow first publishes: a run that names an environment that does not exist creates it without that rule. Required reviewers may be added; each publish then waits for one.
2. **Each package on npm** (an owner of the `@fluxvita` scope), shortly before its first release:
   1. **First publish**, while the package is not on npm yet (npm sets up a trusted publisher only for a package that exists): from the release commit on an up-to-date, clean `main`, run `pnpm check` and `pnpm check:<package>`, then `pnpm pack:<package>` and `pnpm release smoke <package> dist-packages/<tarball>`; publish that tarball, signed in to npm with two-factor authentication, with `pnpm publish dist-packages/<tarball> --tag latest` (this version carries no provenance). Push the tag `<package>-v<version>` and create its GitHub Release as the workflow does.
   2. **Trusted publisher**: on npmjs.com, the package's Settings → Trusted publishing → GitHub Actions: organization `fluxvita`, repository `saveslot-connector-sdks`, workflow filename `release.yml`, environment `npm`. Every later version goes through the workflow.
   3. **Publishing access**: once the workflow has published a version, set the package's publishing access to "Require two-factor authentication and disallow tokens".

The packages are `@fluxvita/saveslot-connector-cli` (`cli`), `@fluxvita/saveslot-connector-android`, `@fluxvita/saveslot-connector-ios`, `@fluxvita/saveslot-connector-flutter` and `@fluxvita/saveslot-connector-react-native`.

## Where to talk

- Bugs, tasks and research: Issues, using the matching template.
- Questions and design discussion: [Discussions](https://github.com/fluxvita/saveslot-connector-sdks/discussions), or the thread of the pull request concerned.
- Security issues: see [`SECURITY.md`](SECURITY.md). Do not open a public issue.

## License

Contributions are licensed under [Apache-2.0](LICENSE).
