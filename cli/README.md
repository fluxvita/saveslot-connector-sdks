# @fluxvita/saveslot-connector-cli

`saveslot-connector` creates a saveslot connector project from a platform package's template: Android, iOS, Flutter or React Native.

```bash
npx @fluxvita/saveslot-connector-cli create Health --platform android
npx @fluxvita/saveslot-connector-cli platforms
npx @fluxvita/saveslot-connector-cli --help
```

It installs the platform package (`@fluxvita/saveslot-connector-<platform>`) into the new project, asks the questions the package's template declares, copies the template, and wires the SDK in as a dependency under `node_modules/`. The questions, the options and what a created project looks like are described in the [repository's README](https://github.com/fluxvita/saveslot-connector-sdks#using-it).

Requires Node 24.22.1 or later on the 24 line, or 26.12.1 or later, and npm.

## License

[Apache-2.0](LICENSE).
