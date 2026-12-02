<!--
Title: a Conventional Commit, e.g. `feat(android): translate the write path`. It becomes the squash commit's subject.
See CONTRIBUTING.md before opening. Delete the hints you do not need.
-->

## Summary

<!-- What changes and why, in a few bullets. Link the issue: "Closes #123". -->

Closes #

## Scope

<!-- What is in this request and what is deliberately left out (follow-ups). Name the packages it touches: cli, android, ios, flutter, react-native. -->

## Spec and docs

<!-- Behaviour changes update docs/zh-CN/spec/ and fixtures/ in this request; reader-facing changes update docs/zh-CN/guide/. Incompatible changes to a public API or to the template format need an approved decision record first. -->

- [ ] No behaviour change, or the spec and `fixtures/` are updated in this request
- [ ] The guide is updated where readers' understanding changes
- [ ] A changeset is added for every package whose published content changes (`pnpm changeset`)

## Validation

<!-- Paste the tail of the output. Say plainly what was not actually run, and which platform toolchains were missing on your machine. -->

- [ ] `pnpm check` passes locally on the head of this pull request, with the toolchain of every platform it touches (paste the result above: CI runs it on Linux only, so iOS is checked only here)
- [ ] Every commit is signed off by its author (`pnpm dco`)

## Review focus

<!-- Where reviewers should look hardest; questions you want answered. -->
