// Tests for saveslot-connector: the pieces, then the whole command against a template in a temporary
// directory (installed with `npm install <directory>`, which needs no network).

import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { parseArgs } from "./args.ts";
import { readDeclaration } from "./declaration.ts";
import { globMatcher } from "./glob.ts";
import { PLATFORMS } from "./platforms.ts";
import { applyRenames, applyReplacements, copyTemplate } from "./render.ts";
import { check } from "./validate.ts";
import { packageSegment, render, slug } from "./values.ts";

const CLI = resolve(import.meta.dirname, "index.ts");
const dirs: string[] = [];

afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

function tree(files: Record<string, string>): string {
  const root = mkdtempSync(join(tmpdir(), "saveslot-connector-"));
  dirs.push(root);
  for (const [path, body] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), body);
  }
  return root;
}

/** A minimal platform package: a declaration and a two-file template. */
function fakePackage(declaration: Record<string, unknown> = {}): string {
  return tree({
    "package.json": JSON.stringify({
      name: "@fluxvita/saveslot-connector-android",
      version: "0.0.1",
    }),
    "saveslot-template.json": JSON.stringify({
      platform: "android",
      displayName: "Android",
      prompts: [
        {
          name: "package",
          flag: "--package",
          message: "Package",
          default: "com.example.{{projectPackage}}",
          validate: "javaPackage",
        },
        {
          name: "minSdk",
          flag: "--min-sdk",
          message: "minSdk, 26 or above",
          default: "26",
          validate: "^(2[6-9]|[3-9][0-9])$",
        },
      ],
      template: { include: ["app/**", "settings.txt"], exclude: ["**/build/**"] },
      replace: [
        { files: ["app/**/*.kt"], from: "com.example.demo", to: "{{package}}" },
        { files: ["settings.txt"], from: "minSdk=26", to: "minSdk={{minSdk}}" },
        { files: ["settings.txt"], from: "sdk=sdk", to: "sdk=node_modules/{{packageName}}/sdk" },
      ],
      rename: [{ from: "app/src/com/example/demo", to: "app/src/{{packagePath}}" }],
      gitignore: ["build/"],
      next: ["cd {{dir}}"],
      ...declaration,
    }),
    "app/src/com/example/demo/Main.kt": "package com.example.demo\n",
    "app/build/out.txt": "built\n",
    "settings.txt": "minSdk=26\nsdk=sdk\n",
    "sdk/Sdk.kt": "// the SDK: not copied\n",
  });
}

function run(cwd: string, ...args: string[]) {
  const r = spawnSync(process.execPath, [CLI, ...args], {
    cwd,
    encoding: "utf8",
    env: { ...process.env, INIT_CWD: cwd },
  });
  return { code: r.status, out: `${r.stdout}${r.stderr}` };
}

describe("arguments", () => {
  it("takes a command, positionals, --name value, --name=value and flags", () => {
    const a = parseArgs(["create", "Health", "--platform", "android", "--min-sdk=28", "-y"]);
    expect(a.command).toBe("create");
    expect(a.positionals).toEqual(["Health"]);
    expect(Object.fromEntries(a.options)).toEqual({
      platform: "android",
      "min-sdk": "28",
      yes: "true",
    });
  });

  it("refuses an option without a value, or given twice", () => {
    expect(() => parseArgs(["create", "--platform"])).toThrow(/needs a value/);
    expect(() => parseArgs(["create", "--from", "a", "--from", "b"])).toThrow(/twice/);
  });
});

describe("validation", () => {
  it("checks package names, connector IDs and project names", () => {
    expect(check("javaPackage", "com.acme.health")).toBeUndefined();
    expect(check("javaPackage", "health")).toMatch(/two segments/);
    expect(check("javaPackage", "com.class.x")).toMatch(/keyword/);
    expect(check("javaPackage", "com.1acme")).toMatch(/start with a letter/);
    expect(check("connectorId", "com.acme.health-sync")).toBeUndefined();
    expect(check("projectName", "Health-2")).toBeUndefined();
    expect(check("projectName", "2Health")).toBeDefined();
    expect(check("^(2[6-9]|[3-9][0-9])$", "25")).toBe("is not accepted");
  });
});

describe("globs and values", () => {
  it("matches ** across directories and * within one name", () => {
    const kt = globMatcher("app/**/*.kt");
    expect(kt("app/Main.kt")).toBe(true);
    expect(kt("app/src/a/Main.kt")).toBe(true);
    expect(kt("app/src/a/Main.java")).toBe(false);
    expect(globMatcher("gradle/**")("gradle/wrapper/gradle-wrapper.jar")).toBe(true);
    expect(globMatcher("**/build/**")("app/build/out.txt")).toBe(true);
    expect(globMatcher("gradlew")("gradlew.bat")).toBe(false);
  });

  it("renders values and refuses an unknown one", () => {
    expect(render("com.example.{{projectPackage}}", new Map([["projectPackage", "health"]]))).toBe(
      "com.example.health",
    );
    expect(() => render("{{nope}}", new Map())).toThrow(/no value/);
    expect(slug("My Health App")).toBe("my-health-app");
    expect(packageSegment("My-Health")).toBe("myhealth");
    expect(packageSegment("2fa")).toBe("app2fa");
  });
});

describe("rendering", () => {
  it("copies what the template includes, replaces, renames and removes the emptied directories", () => {
    const pkg = fakePackage();
    const project = tree({});
    const d = readDeclaration(pkg);
    expect(copyTemplate(pkg, project, d, [])).toBe(2);
    const values = new Map([
      ["package", "com.acme.health"],
      ["packagePath", "com/acme/health"],
      ["minSdk", "28"],
      ["packageName", "@fluxvita/saveslot-connector-android"],
    ]);
    applyReplacements(project, d, values);
    applyRenames(project, d, values);
    expect(readFileSync(join(project, "app/src/com/acme/health/Main.kt"), "utf8")).toBe(
      "package com.acme.health\n",
    );
    expect(readFileSync(join(project, "settings.txt"), "utf8")).toBe(
      "minSdk=28\nsdk=node_modules/@fluxvita/saveslot-connector-android/sdk\n",
    );
    expect(existsSync(join(project, "app/src/com/example"))).toBe(false);
    expect(existsSync(join(project, "app/build"))).toBe(false);
    expect(existsSync(join(project, "sdk"))).toBe(false);
  });

  it("fails when a replacement finds nothing: the template and its declaration disagree", () => {
    const pkg = fakePackage({ replace: [{ files: ["settings.txt"], from: "absent", to: "x" }] });
    const project = tree({});
    const d = readDeclaration(pkg);
    copyTemplate(pkg, project, d, []);
    expect(() => applyReplacements(project, d, new Map())).toThrow(/finds "absent" in none/);
  });

  it("keeps renames inside the project, as written and once filled in", () => {
    for (const rename of [
      [{ from: "app/src/com/example/demo", to: "../escaped" }],
      [{ from: "../../Documents", to: "app/x" }],
      [{ from: "app/src/com/example/demo", to: "/tmp/escaped" }],
    ]) {
      expect(() => readDeclaration(fakePackage({ rename }))).toThrow(/inside the project/);
    }
    const pkg = fakePackage();
    const project = tree({});
    const d = readDeclaration(pkg);
    copyTemplate(pkg, project, d, []);
    expect(() => applyRenames(project, d, new Map([["packagePath", "../../escaped"]]))).toThrow(
      /inside the project/,
    );
    expect(existsSync(join(project, "app/src/com/example/demo/Main.kt"))).toBe(true);
  });

  it("counts a text for every rule that has it, not only the first", () => {
    const pkg = fakePackage({
      replace: [
        { files: ["settings.txt"], from: "minSdk=26", to: "minSdk={{minSdk}}" },
        { files: ["*.txt"], from: "minSdk=26", to: "minSdk={{minSdk}}" },
      ],
    });
    const project = tree({});
    const d = readDeclaration(pkg);
    copyTemplate(pkg, project, d, []);
    applyReplacements(project, d, new Map([["minSdk", "28"]]));
    expect(readFileSync(join(project, "settings.txt"), "utf8")).toBe("minSdk=28\nsdk=sdk\n");
  });

  it("refuses a declaration whose default fails its own rule", () => {
    const pkg = fakePackage({
      prompts: [
        { name: "minSdk", flag: "--min-sdk", message: "m", default: "25", validate: "^(2[6-9])$" },
      ],
    });
    expect(() => readDeclaration(pkg)).toThrow(/default of --min-sdk/);
  });

  it("takes an empty default, for a setting left unset, and refuses one that is not text", () => {
    const team = { name: "team", flag: "--team-id", message: "t", validate: "^([A-Z0-9]{10})?$" };
    const d = readDeclaration(fakePackage({ prompts: [{ ...team, default: "" }] }));
    expect(d.prompts[0]?.default).toBe("");
    expect(() => readDeclaration(fakePackage({ prompts: [{ ...team, default: 1 }] }))).toThrow(
      /prompts\[0\]\.default must be text/,
    );
  });
});

describe("saveslot-connector create", () => {
  it("creates a project from a template directory given by a relative path", () => {
    const work = tree({});
    const pkg = fakePackage();
    const from = join("..", pkg.split("/").pop() ?? "");
    const r = run(
      work,
      "create",
      "Health",
      "--platform",
      "android",
      "--from",
      from,
      "--publisher",
      "Acme",
      "--min-sdk",
      "30",
      "--yes",
    );
    expect(r.out).toMatch(/Created\s+Health/);
    expect(r.code).toBe(0);
    const project = join(work, "Health");
    // The SDK is wired by a path relative to the project.
    const manifest = JSON.parse(readFileSync(join(project, "package.json"), "utf8"));
    expect(manifest.dependencies["@fluxvita/saveslot-connector-android"]).toMatch(/^file:\.\.\//);
    expect(
      readlinkSync(join(project, "node_modules/@fluxvita/saveslot-connector-android")),
    ).toMatch(/^\.\./);
    expect(readFileSync(join(project, "settings.txt"), "utf8")).toContain("minSdk=30");
    expect(existsSync(join(project, "app/src/com/example/health/Main.kt"))).toBe(true);
    expect(readFileSync(join(project, ".gitignore"), "utf8")).toBe("node_modules/\nbuild/\n");
    expect(readdirSync(work)).toEqual(["Health"]);
  });

  it("takes the platform's template beside the CLI when no --from is given", () => {
    const work = tree({});
    const r = run(
      work,
      "create",
      "Health",
      "--platform",
      "android",
      "--publisher",
      "Acme",
      "--yes",
    );
    expect(r.code, r.out).toBe(0);
    const manifest = JSON.parse(readFileSync(join(work, "Health/package.json"), "utf8"));
    expect(manifest.dependencies["@fluxvita/saveslot-connector-android"]).toMatch(
      /^file:\.\.\/.*\/android$/,
    );
    expect(
      existsSync(join(work, "Health/app/src/main/kotlin/com/example/health/MainActivity.kt")),
    ).toBe(true);
  });

  it("creates an iOS project: the target renamed, the SDK reached under node_modules/", () => {
    const work = tree({});
    const r = run(
      work,
      "create",
      "Health-Sync",
      "--platform",
      "ios",
      "--publisher",
      "Acme",
      "--target",
      "HealthSync",
      "--yes",
    );
    expect(r.code, r.out).toBe(0);
    const app = join(work, "Health-Sync/App");
    const pbxproj = readFileSync(join(app, "HealthSync.xcodeproj/project.pbxproj"), "utf8");
    expect(pbxproj).toContain('relativePath = "../node_modules/@fluxvita/saveslot-connector-ios";');
    expect(pbxproj).toContain("path = HealthSync;");
    expect(pbxproj).not.toContain("Demo");
    expect(
      existsSync(join(app, "HealthSync.xcodeproj/xcshareddata/xcschemes/HealthSync.xcscheme")),
    ).toBe(true);
    const config = readFileSync(join(app, "Config/Project.xcconfig"), "utf8");
    expect(config).toContain("PRODUCT_BUNDLE_IDENTIFIER = com.example.healthsync\n");
    expect(config).toContain("INFOPLIST_KEY_CFBundleDisplayName = Health-Sync\n");
    const main = readFileSync(join(app, "HealthSync/DemoApp.swift"), "utf8");
    expect(main).toContain('id: "com.example.healthsync"');
    expect(main).toContain('publisher: "Acme"');
    expect(existsSync(join(app, "Demo"))).toBe(false);
  });

  it("stops on a wrong answer with exit code 2, leaving nothing behind", () => {
    const work = tree({});
    const pkg = fakePackage();
    for (const args of [
      ["--min-sdk", "25", "--publisher", "Acme"],
      ["--package", "health", "--publisher", "Acme"],
      ["--colour", "red", "--publisher", "Acme"],
      [],
    ]) {
      const r = run(
        work,
        "create",
        "Health",
        "--platform",
        "android",
        "--from",
        pkg,
        "--yes",
        ...args,
      );
      expect(r.code, r.out).toBe(2);
    }
    expect(readdirSync(work)).toEqual([]);
  });

  it("refuses a target that exists and is not empty", () => {
    const work = tree({ "Health/keep.txt": "mine\n" });
    const r = run(
      work,
      "create",
      "Health",
      "--platform",
      "android",
      "--from",
      fakePackage(),
      "--publisher",
      "Acme",
      "--yes",
    );
    expect(r.code).toBe(2);
    expect(r.out).toContain("exists and is not empty");
    expect(readFileSync(join(work, "Health/keep.txt"), "utf8")).toBe("mine\n");
  });
});

describe("templates for several targets", () => {
  /** A package whose template is in example/, for two targets, one of them with its own files. */
  function multiPackage(): string {
    return tree({
      "package.json": JSON.stringify({
        name: "@fluxvita/saveslot-connector-flutter",
        version: "0.0.1",
      }),
      "saveslot-template.json": JSON.stringify({
        platform: "flutter",
        displayName: "Flutter",
        targets: {
          name: "targets",
          flag: "--targets",
          message: "Platforms",
          choices: [
            { value: "android", label: "Android", paths: ["android/**"] },
            { value: "web", label: "Web", paths: ["web/**"] },
          ],
          default: ["android"],
        },
        prompts: [],
        template: { root: "example", include: ["**"], exclude: ["**/build/**"] },
        replace: [
          { files: ["lib/main.dart"], from: "id: 'com.example.demo'", to: "id: '{{connectorId}}'" },
          {
            files: ["lib/main.dart", "android/app.kts", "android/src/**/*.kt"],
            from: "com.example.demo",
            to: "{{package}}",
          },
          { files: ["lib/main.dart"], from: "© com.example.", to: "© {{publisher}}." },
          { files: ["lib/main.dart"], from: "demo", to: "{{dartName}}" },
          { files: ["web/index.html"], from: "Demo App", to: "{{displayName}}", targets: ["web"] },
        ],
        rename: [
          {
            from: "android/src/com/example/demo",
            to: "android/src/{{packagePath}}",
            targets: ["android"],
          },
        ],
      }),
      "example/lib/main.dart":
        "id: 'com.example.demo'\npackages: 'com.example.demo'\n© com.example.\nimport demo;\n",
      "example/android/app.kts": "applicationId = com.example.demo\n",
      "example/android/src/com/example/demo/Main.kt": "package com.example.demo\n",
      "example/web/index.html": "<title>Demo App</title>\n",
      "example/build/out.txt": "built\n",
      "sdk/lib/sdk.dart": "// the SDK: not copied\n",
    });
  }
  const values = (pkg: string) =>
    new Map([
      ["connectorId", "com.acme.sync"],
      ["package", pkg],
      ["packagePath", pkg.replaceAll(".", "/")],
      ["publisher", "Acme"],
      ["dartName", "acme_demo"],
      ["displayName", "Acme"],
    ]);

  it("copies the template's root, leaving out the targets not chosen and their rules", () => {
    const pkg = multiPackage();
    const project = tree({});
    const d = readDeclaration(pkg);
    expect(copyTemplate(pkg, project, d, ["android"])).toBe(3);
    applyReplacements(project, d, values("com.acme.app"), ["android"]);
    applyRenames(project, d, values("com.acme.app"), ["android"]);
    expect(existsSync(join(project, "web"))).toBe(false);
    expect(existsSync(join(project, "lib/main.dart"))).toBe(true);
    expect(existsSync(join(project, "example"))).toBe(false);
    expect(readFileSync(join(project, "android/src/com/acme/app/Main.kt"), "utf8")).toBe(
      "package com.acme.app\n",
    );
  });

  it("replaces in one pass: no rule rewrites what another wrote, the longest text wins", () => {
    const pkg = multiPackage();
    const project = tree({});
    const d = readDeclaration(pkg);
    copyTemplate(pkg, project, d, ["android", "web"]);
    // A package holding the template's own texts: "com.example" and "demo".
    applyReplacements(project, d, values("com.example.demo.app"), ["android", "web"]);
    expect(readFileSync(join(project, "lib/main.dart"), "utf8")).toBe(
      "id: 'com.acme.sync'\npackages: 'com.example.demo.app'\n© Acme.\nimport acme_demo;\n",
    );
    expect(readFileSync(join(project, "web/index.html"), "utf8")).toBe("<title>Acme</title>\n");
  });

  it("renames into a parent or a child of the template's directory", () => {
    for (const pkg of ["com.example", "com.example.demo.app"]) {
      const source = multiPackage();
      const project = tree({});
      const d = readDeclaration(source);
      copyTemplate(source, project, d, ["android"]);
      applyRenames(project, d, values(pkg), ["android"]);
      const dir = join(project, "android/src", ...pkg.split("."));
      expect(readFileSync(join(dir, "Main.kt"), "utf8"), pkg).toBe("package com.example.demo\n");
    }
  });

  it("checks IDs and names that go into every platform's files", () => {
    expect(check("appId", "com.acme.health")).toBeUndefined();
    expect(check("appId", "com.acme.my_app")).toMatch(/letters and digits only/);
    expect(check("appId", "com.acme.my-app")).toMatch(/letters and digits only/);
    expect(check("dartName", "acme_health")).toBeUndefined();
    expect(check("dartName", "Acme")).toBeDefined();
    expect(check("dartName", "class")).toMatch(/keyword/);
    expect(check("displayName", "Acme Health")).toBeUndefined();
    expect(check("displayName", 'Acme "Health"')).toMatch(/must not hold/);
    // Android reads a string resource starting with @ or ? as a reference to another resource.
    expect(check("displayName", "@Health")).toMatch(/start with/);
    expect(check("displayName", "?Health")).toMatch(/start with/);
    expect(check("displayName", "Health @ Home")).toBeUndefined();
    expect(check("plainText", "R&D")).toMatch(/must not hold/);
  });
});

describe("help", () => {
  it("lists every platform the CLI knows", () => {
    const r = run(tree({}), "--help");
    expect(r.code).toBe(0);
    for (const pl of PLATFORMS) expect(r.out).toContain(pl.name);
  });

  it("lists the platforms in columns, a space at least between them", () => {
    const r = run(tree({}), "platforms");
    expect(r.code).toBe(0);
    for (const pl of PLATFORMS) {
      expect(r.out).toMatch(new RegExp(`${pl.name} +${pl.displayName} +${pl.packageName}`));
    }
  });
});

describe("templates with a package.json of their own", () => {
  it("makes the template's package.json the project's, without the platform package", () => {
    const pkg = tree({
      "package.json": JSON.stringify({
        name: "@fluxvita/saveslot-connector-react-native",
        version: "0.0.1",
      }),
      "saveslot-template.json": JSON.stringify({
        platform: "react-native",
        displayName: "React Native",
        prompts: [],
        template: { root: "example", include: ["**"] },
        replace: [
          { files: ["package.json"], from: '"name": "demo"', to: '"name": "{{projectSlug}}"' },
        ],
        next: ["npm install"],
      }),
      "example/package.json":
        '{\n  "name": "demo",\n  "dependencies": { "left-pad": "1.3.0" }\n}\n',
      "example/App.tsx": "export default 1;\n",
    });
    const work = tree({});
    const r = run(
      work,
      "create",
      "Health",
      "--platform",
      "react-native",
      "--from",
      pkg,
      "--publisher",
      "Acme",
      "--yes",
    );
    expect(r.code, r.out).toBe(0);
    const project = join(work, "Health");
    expect(JSON.parse(readFileSync(join(project, "package.json"), "utf8"))).toEqual({
      name: "health",
      dependencies: { "left-pad": "1.3.0" },
    });
    // The platform package was needed only to create the project.
    expect(existsSync(join(project, "node_modules"))).toBe(false);
    expect(existsSync(join(project, "package-lock.json"))).toBe(false);
  });
});
