// Tests for the release of the packages (./release.ts): their tags and dist-tags, what a packed
// package must hold, the GitHub Release's text, and that the packages, the root scripts and the
// release workflow agree.

import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  distTagOf,
  EMBEDDED_VERSIONS,
  embeddedVersionProblems,
  ignoredFor,
  isPackage,
  PACKAGES,
  type PackageKey,
  REPOSITORY,
  releaseNotes,
  SMOKE_BUILDS,
  SMOKE_PROJECT,
  tagOf,
  tarballProblems,
  withVersion,
  workspace,
} from "./release.ts";

const REPO = resolve(import.meta.dirname, "..");
const read = (path: string) => readFileSync(join(REPO, path), "utf8");

describe("a release of a package", () => {
  it("is tagged by the package's directory and the version", () => {
    expect(tagOf("android", "0.2.0")).toBe("android-v0.2.0");
    expect(tagOf("react-native", "1.0.0-rc.1")).toBe("react-native-v1.0.0-rc.1");
    expect(tagOf("cli", "0.1.0")).toBe("cli-v0.1.0");
  });

  it("goes to latest, and a prerelease to next", () => {
    expect(distTagOf("0.2.0")).toBe("latest");
    expect(distTagOf("1.0.0-rc.0")).toBe("next");
  });

  it("versions one package and leaves the changesets of the others alone", () => {
    const names = Object.fromEntries(PACKAGES.map((k) => [k, `@x/${k}`])) as Record<
      PackageKey,
      string
    >;
    expect(ignoredFor(names, "ios")).toEqual([
      "@x/cli",
      "@x/android",
      "@x/flutter",
      "@x/react-native",
    ]);
    expect(isPackage("ios")).toBe(true);
    expect(isPackage("kernel")).toBe(false);
  });
});

describe("the packages", () => {
  const packages = workspace(REPO);

  it("are the workspace's", () => {
    const listed = read("pnpm-workspace.yaml")
      .split("\n")
      .map((l) => /^\s+-\s+(\S+)/.exec(l)?.[1])
      .filter((x) => x !== undefined);
    expect([...listed].sort()).toEqual([...PACKAGES].sort());
  });

  it("are publishable: public, this repository and directory, LICENSE and NOTICE as the root's", () => {
    for (const key of PACKAGES) {
      const m = JSON.parse(read(`${key}/package.json`)) as Record<string, unknown>;
      expect(m["private"], key).toBeUndefined();
      expect(m["license"], key).toBe("Apache-2.0");
      expect(m["publishConfig"], key).toEqual({ access: "public" });
      expect(m["repository"], key).toEqual({
        type: "git",
        url: `git+https://github.com/${REPOSITORY}.git`,
        directory: key,
      });
      expect(m["files"], key).toEqual(
        expect.arrayContaining(["LICENSE", "NOTICE", "CHANGELOG.md"]),
      );
      expect(read(`${key}/LICENSE`), `${key}/LICENSE`).toBe(read("LICENSE"));
      expect(read(`${key}/NOTICE`), `${key}/NOTICE`).toBe(read("NOTICE"));
      expect(packages[key].dir).toBe(key);
    }
  });

  it("include the CLI as JavaScript, built before it is packed", () => {
    const cli = JSON.parse(read("cli/package.json")) as {
      bin: Record<string, string>;
      scripts: Record<string, string>;
    };
    expect(cli.bin).toEqual({ "saveslot-connector": "./dist/index.js" });
    expect(cli.scripts["prepack"]).toBe("pnpm run build");
  });

  it("each have a version, pack and check script at the root", () => {
    const scripts = (JSON.parse(read("package.json")) as { scripts: Record<string, string> })
      .scripts;
    for (const key of PACKAGES) {
      expect(scripts[`version:${key}`]).toBe(`node scripts/release.ts version ${key}`);
      expect(scripts[`pack:${key}`]).toBe(`node scripts/release.ts pack ${key} dist-packages`);
      expect(scripts[`check:${key}`], key).toBeDefined();
    }
  });
});

describe("a packed package", () => {
  const MANIFEST = {
    name: "@fluxvita/saveslot-connector-android",
    version: "0.2.0",
    license: "Apache-2.0",
    repository: {
      type: "git",
      url: "git+https://github.com/fluxvita/saveslot-connector-sdks.git",
      directory: "android",
    },
    files: [
      "README.md",
      "saveslot-template.json",
      "app/src/",
      "gradlew",
      "LICENSE",
      "NOTICE",
      "CHANGELOG.md",
    ],
    publishConfig: { access: "public" },
  };
  const EXPECTED = { name: MANIFEST.name, version: MANIFEST.version };
  const ENTRIES = [
    "package/package.json",
    "package/README.md",
    "package/LICENSE",
    "package/NOTICE",
    "package/saveslot-template.json",
    "package/gradlew",
    "package/app/src/main/AndroidManifest.xml",
  ];

  it("holds its files, the README, the license and the notice", () => {
    expect(tarballProblems("android", ENTRIES, MANIFEST, EXPECTED)).toEqual([]);
  });

  it("reports what it lacks, a file `files` names among them", () => {
    expect(
      tarballProblems(
        "android",
        ENTRIES.filter((e) => !/NOTICE|template|gradlew/.test(e)),
        MANIFEST,
        EXPECTED,
      ),
    ).toEqual([
      "the tarball has no NOTICE",
      "the tarball has no saveslot-template.json",
      'the tarball has nothing of saveslot-template.json, which "files" names',
      'the tarball has nothing of gradlew, which "files" names',
      'the tarball has nothing of NOTICE, which "files" names',
    ]);
  });

  it("reports build output, local settings, credentials and service files, but not the React Native debug keystore", () => {
    expect(
      tarballProblems(
        "android",
        [
          ...ENTRIES,
          "package/app/build/outputs/app.apk",
          "package/example/.dart_tool/package_config.json",
          "package/example/pubspec.lock",
          "package/local.properties",
          "package/example/android/app/release.keystore",
          "package/example/android/app/debug.keystore",
          "package/App/Demo.xcodeproj/xcuserdata/a.xcuserdatad/x.plist",
          "package/.env",
          "package/android/key.properties",
          "package/app/google-services.json",
          "package/App/GoogleService-Info.plist",
          "package/certs/signing.pem",
          "package/app/src/main/build.gradle",
        ],
        MANIFEST,
        EXPECTED,
      ),
    ).toEqual([
      "the tarball holds .env",
      "the tarball holds App/Demo.xcodeproj/xcuserdata/a.xcuserdatad/x.plist",
      "the tarball holds App/GoogleService-Info.plist",
      "the tarball holds android/key.properties",
      "the tarball holds app/build/outputs/app.apk",
      "the tarball holds app/google-services.json",
      "the tarball holds certs/signing.pem",
      "the tarball holds example/.dart_tool/package_config.json",
      "the tarball holds example/android/app/release.keystore",
      "the tarball holds example/pubspec.lock",
      "the tarball holds local.properties",
    ]);
  });

  it("reports a manifest npm should not get as this package", () => {
    expect(
      tarballProblems(
        "android",
        ENTRIES,
        {
          ...MANIFEST,
          version: "0.1.0",
          private: true,
          license: "MIT",
          publishConfig: {},
          repository: { ...MANIFEST.repository, directory: "ios" },
          dependencies: { x: "workspace:*" },
        },
        EXPECTED,
      ),
    ).toEqual([
      "the packed package.json has version 0.1.0, not 0.2.0",
      "the packed package.json is private",
      'the packed package.json has no publishConfig.access "public"',
      "the packed package.json's license is not Apache-2.0",
      "the packed package.json's repository is not fluxvita/saveslot-connector-sdks with directory android (npm checks it against the provenance)",
      "the packed package.json has a workspace: range",
    ]);
  });

  it("is, for the CLI, its JavaScript build and a command that runs from node_modules", () => {
    const cli = {
      ...MANIFEST,
      name: "@fluxvita/saveslot-connector-cli",
      repository: { ...MANIFEST.repository, directory: "cli" },
      files: ["dist", "README.md", "LICENSE", "NOTICE", "CHANGELOG.md"],
      bin: { "saveslot-connector": "./dist/index.js" },
    };
    const entries = [
      "package/package.json",
      "package/README.md",
      "package/LICENSE",
      "package/NOTICE",
      "package/dist/index.js",
      "package/dist/args.js",
    ];
    const expected = { name: "@fluxvita/saveslot-connector-cli", version: "0.2.0" };
    expect(tarballProblems("cli", entries, cli, expected)).toEqual([]);
    expect(
      tarballProblems(
        "cli",
        [
          "package/package.json",
          "package/README.md",
          "package/LICENSE",
          "package/NOTICE",
          "package/src/index.ts",
        ],
        { ...cli, bin: { "saveslot-connector": "./src/index.ts" } },
        expected,
      ),
    ).toEqual([
      'the tarball has nothing of dist, which "files" names',
      "the tarball holds src/index.ts: the CLI ships its build only",
      "the command ./src/index.ts is not JavaScript: Node runs no TypeScript from node_modules",
    ]);
    expect(tarballProblems("cli", entries, { ...cli, bin: undefined }, expected)).toEqual([
      "the CLI's package.json has no bin",
    ]);
  });
});

describe("the version a package's sources carry", () => {
  it("is its package.json's in every package of the repository", () => {
    const packages = workspace(REPO);
    for (const key of PACKAGES) {
      expect(
        embeddedVersionProblems(key, packages[key].version, (file) => read(`${key}/${file}`)),
      ).toEqual([]);
    }
  });

  it("is reported when a file says another version, or none", () => {
    const files: Record<string, string> = {
      "lib/src/connector_client.dart": "const String sdkVersion = '0.0.1';\n",
      "pubspec.yaml": "name: saveslot_connector\ndescription: x\n",
    };
    expect(embeddedVersionProblems("flutter", "0.1.0", (file) => files[file] ?? "")).toEqual([
      "flutter/lib/src/connector_client.dart says 0.0.1, its package.json 0.1.0",
      "flutter/pubspec.yaml has no version where one is expected",
    ]);
  });

  it("is rewritten in place, the rest of the file left as it was", () => {
    const [kotlin] = EMBEDDED_VERSIONS.android;
    const pubspec = EMBEDDED_VERSIONS.flutter.find((v) => v.file === "pubspec.yaml");
    if (kotlin === undefined || pubspec === undefined) throw new Error("no such pattern");
    expect(
      withVersion(
        '  companion object {\n    const val SDK_VERSION = "0.0.1"\n',
        kotlin.pattern,
        "0.1.0",
      ),
    ).toBe('  companion object {\n    const val SDK_VERSION = "0.1.0"\n');
    expect(withVersion("name: x\nversion: 0.0.1\nenvironment:\n", pubspec.pattern, "0.1.0")).toBe(
      "name: x\nversion: 0.1.0\nenvironment:\n",
    );
    expect(() => withVersion("name: x\n", pubspec.pattern, "0.1.0")).toThrow();
  });
});

describe("the smoke test of a platform package", () => {
  it("builds the project the CLI creates, named as the iOS scheme it builds", () => {
    expect(Object.keys(SMOKE_BUILDS).sort()).toEqual(PACKAGES.filter((k) => k !== "cli").sort());
    expect(SMOKE_BUILDS.ios.steps[0]?.args).toEqual(
      expect.arrayContaining([`App/${SMOKE_PROJECT}.xcodeproj`, SMOKE_PROJECT]),
    );
    // React Native's lockfile ships in the package (npm packs it), so the project installs with ci.
    expect(SMOKE_BUILDS["react-native"].steps[0]?.args[0]).toBe("ci");
  });
});

describe("the GitHub Release of a version", () => {
  const NAME = "@fluxvita/saveslot-connector-android";
  const changelog = [
    `# ${NAME}`,
    "",
    "## 0.3.0",
    "",
    "### Minor Changes",
    "",
    "- 0123abc: A new call.",
    "",
    "  Its second paragraph.",
    "",
    "### Patch Changes",
    "",
    "- 4567def0123456789abcdef0123456789abcdef0: A fix.",
    "",
    "## 0.2.0",
    "",
    "### Minor Changes",
    "",
    "- 89abcde: The version before.",
    "",
  ].join("\n");

  it("gives the npm package and its dist-tag, then the version's entries without headings or commits", () => {
    expect(releaseNotes(changelog, NAME, "0.3.0", "latest")).toBe(
      [
        `npm: \`${NAME}@0.3.0\` (dist-tag \`latest\`)`,
        "",
        "- A new call.",
        "",
        "  Its second paragraph.",
        "",
        "- A fix.",
        "",
      ].join("\n"),
    );
    expect(releaseNotes(changelog, NAME, "0.2.0", "next")).toBe(
      `npm: \`${NAME}@0.2.0\` (dist-tag \`next\`)\n\n- The version before.\n`,
    );
  });

  it("gives the npm line alone for a version the CHANGELOG does not have", () => {
    expect(releaseNotes("", NAME, "0.4.0", "latest")).toBe(
      `npm: \`${NAME}@0.4.0\` (dist-tag \`latest\`)\n`,
    );
  });
});

describe("the release workflow", () => {
  const workflow = read(".github/workflows/release.yml");

  it("offers every package, and nothing else", () => {
    const options = /options: \[([^\]]*)\]/
      .exec(workflow)?.[1]
      ?.split(",")
      .map((s) => s.trim());
    expect(options).toEqual([...PACKAGES]);
  });

  it("publishes through OIDC only: no token, no registry, in the environment npm", () => {
    expect(workflow).not.toMatch(/NPM_TOKEN|NODE_AUTH_TOKEN|registry-url|secrets\./);
    expect(workflow).toContain("environment: npm");
    expect(workflow).toContain("id-token: write");
    expect(workflow.match(/environment:/g)).toHaveLength(1);
    expect(workflow.match(/id-token: write/g)).toHaveLength(1);
    expect(workflow).toMatch(/pnpm publish "\$RUNNER_TEMP\/pack\/\$TARBALL" --tag "\$DIST_TAG"/);
  });

  it("refuses off main, a version tagged or on npm, and a commit ci did not pass", () => {
    expect(workflow).toContain('if [ "$GITHUB_REF" != "refs/heads/main" ]');
    expect(workflow).toContain('git rev-parse -q --verify "refs/tags/$TAG"');
    expect(workflow).toContain('npm view "${NAME}@${VERSION}" version');
    expect(workflow).toContain('gh run list --workflow ci --commit "$GITHUB_SHA" --event push');
  });

  it("checks iOS on macOS, and publishes nothing on a dry run", () => {
    expect(workflow).toContain("inputs.package == 'ios' && 'macos-26'");
    expect(workflow).toContain("if: ${{ !inputs.dry_run }}");
  });

  it("pins every action to a commit", () => {
    for (const line of workflow.split("\n").filter((l) => /^\s+(- )?uses:/.test(l))) {
      expect(line, line).toMatch(/@[0-9a-f]{40} # v\d/);
    }
  });
});
