# Security policy

English · [简体中文](SECURITY.zh-CN.md)

## Reporting a vulnerability

Report security issues privately through the repository's private vulnerability reporting (on GitHub: the **Security** tab, then **Report a vulnerability**). Do not open a public issue, discussion or pull request for a vulnerability.

Include what you found, how to reproduce it, the affected package and version (or commit), and the impact you expect. We will acknowledge the report, keep you informed while we work on a fix, and credit you in the advisory unless you prefer not to be named.

## Supported versions

The packages are before 1.0. Security fixes go into the latest release of each package only.

## Scope

This repository holds the connector SDKs, their project templates and the CLI that creates projects from them. Issues in the saveslot service itself belong to the saveslot project. A connector built from a template is its developer's code: how it stores the credentials of the external system it reads is its own responsibility, though a template that teaches an unsafe pattern is in scope.
