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
- **Changesets.** A change to what a package publishes comes with a changeset (`pnpm changeset`) naming the package and the level of the version bump. Each package is versioned and released on its own.
- **Never commit** secrets, internal addresses, or personal information unrelated to the project. Test data is fictional.
- Run `pnpm check` locally on the head you push and paste the result in the pull request. CI runs the quick checks and `pnpm check` on Linux, not the platform checks; a change that touches a platform must be checked on a machine with that platform's toolchain (Xcode for iOS).

## Running the checks

`pnpm check` runs the type check, Biome and the tests (the CLI's and the check scripts'); `pnpm check:<package>` runs a platform's checks. `pnpm test:integration` and the release scripts below are planned (see "Status" in the README).

- `pnpm terms` checks for forbidden terms and ruling-number references. CI runs it too, but run it before pushing; it checks the term list only when `SAVESLOT_FORBIDDEN_TERMS_B64` is set (the list is not in the repository), and ruling-number references always.
- `pnpm check` checks everything; `pnpm check:<package>` (`cli`, `android`, `ios`, `flutter`, `react-native`) checks one package.
- A platform whose toolchain is missing on your machine (Android SDK and JDK, Xcode, Flutter, Node for React Native) is skipped, and the output says so. A pull request that touches a platform must be checked on a machine with that platform's toolchain.
- `pnpm test:integration` runs `init` and `write` of each SDK against a real saveslot service. Run it when a change touches requests, retries or idempotency keys.

## Releasing

Releases are published by a maintainer from their own machine, never from CI:

1. `pnpm version:<package>` consumes the package's changesets, bumps its version, writes its changelog and records it in the compatibility table. Open a pull request with it, titled `chore(release): <package> <version>`.
2. Once it is merged, on an up-to-date and clean `main`, run `pnpm release:<package>` (or `pnpm release` for every package whose version is not on npm yet). It refuses to run anywhere else, runs the package's full check (no platform may be skipped), packs and verifies the package, publishes it with the maintainer's own npm account, and tags it.
3. `--dry-run` goes through every step but publishing and tagging.

## Where to talk

- Bugs, tasks and research: Issues, using the matching template.
- Questions and design discussion: [Discussions](https://github.com/fluxvita/saveslot-connector-sdks/discussions), or the thread of the pull request concerned.
- Security issues: see [`SECURITY.md`](SECURITY.md). Do not open a public issue.

## License

Contributions are licensed under [Apache-2.0](LICENSE).
