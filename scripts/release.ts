// Releasing the packages of this repository, each on its own (CONTRIBUTING.md, "Releasing"). The
// release workflow (.github/workflows/release.yml) calls it; a maintainer runs the same commands
// locally before a release.
//
// Usage:
//   node scripts/release.ts version <package>        `changeset version` for that package only: its
//                                                    version and changelog, and the version its
//                                                    sources carry (EMBEDDED_VERSIONS); the
//                                                    changesets of the other packages are left
//   node scripts/release.ts info <package>           the package's npm name, version, git tag,
//                                                    directory and dist-tag, as `key=value` lines
//   node scripts/release.ts pack <package> <dir>     packs the package into <dir> as npm will get
//                                                    it, checks what the tarball holds, and prints
//                                                    `tarball=…` and `sha256=…`
//   node scripts/release.ts smoke <package> <tgz>    the packed package in a clean project: the CLI
//                                                    installed and run; a platform package made
//                                                    into a project by the CLI, which is built
//   node scripts/release.ts notes <package> <dist-tag>
//                                                    the GitHub Release's text of the package's
//                                                    version: the npm package and its dist-tag,
//                                                    then the version's entries of its CHANGELOG
//
// <package> is a directory of the workspace: cli, android, ios, flutter, react-native.
// `smoke … --no-build` only creates the project (a machine without the platform's toolchain);
// `--keep` leaves the temporary directory for a look afterwards.

import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, delimiter, join, resolve } from "node:path";

export const REPOSITORY = "fluxvita/saveslot-connector-sdks";

/** The packages, by their directory, which is also the name a release uses (`android-v0.1.0`). */
export const PACKAGES = ["cli", "android", "ios", "flutter", "react-native"] as const;
export type PackageKey = (typeof PACKAGES)[number];

export function isPackage(key: string): key is PackageKey {
  return (PACKAGES as readonly string[]).includes(key);
}

/** The git tag of a version of a package. */
export function tagOf(key: PackageKey, version: string): string {
  return `${key}-v${version}`;
}

/** The npm dist-tag a version is published under: a prerelease (`0.2.0-rc.0`) goes to `next`. */
export function distTagOf(version: string): "latest" | "next" {
  return version.includes("-") ? "next" : "latest";
}

/** The npm names `changeset version` leaves alone to version `key` only. */
export function ignoredFor(names: Readonly<Record<PackageKey, string>>, key: PackageKey): string[] {
  return PACKAGES.filter((k) => k !== key).map((k) => names[k]);
}

/**
 * Where a package writes its own version besides package.json, by file in its directory: the
 * version an SDK sends in its User-Agent, and Flutter's pubspec. The second group of each pattern
 * is the version. `version` rewrites them; `pack`, and a test on every pull request, refuse a
 * package whose files say another version than its package.json.
 */
export const EMBEDDED_VERSIONS: Readonly<
  Record<PackageKey, readonly { file: string; pattern: RegExp }[]>
> = {
  cli: [],
  android: [
    {
      file: "sdk/src/main/kotlin/com/fluxvita/saveslot/connector/ConnectorClient.kt",
      pattern: /(const val SDK_VERSION = ")([^"]*)(")/,
    },
  ],
  ios: [
    {
      file: "Sources/SaveslotConnector/ConnectorClient.swift",
      pattern: /(public static let sdkVersion = ")([^"]*)(")/,
    },
  ],
  flutter: [
    { file: "lib/src/connector_client.dart", pattern: /(const String sdkVersion = ')([^']*)(')/ },
    { file: "pubspec.yaml", pattern: /^(version: )(\S+)()$/m },
  ],
  "react-native": [],
};

/** Each file of `key` that does not say `version`, one line each; `read` takes a file's path. */
export function embeddedVersionProblems(
  key: PackageKey,
  version: string,
  read: (file: string) => string,
): string[] {
  const problems: string[] = [];
  for (const { file, pattern } of EMBEDDED_VERSIONS[key]) {
    const found = pattern.exec(read(file))?.[2];
    if (found === undefined) problems.push(`${key}/${file} has no version where one is expected`);
    else if (found !== version)
      problems.push(`${key}/${file} says ${found}, its package.json ${version}`);
  }
  return problems;
}

/** `text` with the version `pattern` finds set to `version`. */
export function withVersion(text: string, pattern: RegExp, version: string): string {
  if (!pattern.test(text)) throw new Error(`no version matching ${pattern} to rewrite`);
  return text.replace(
    pattern,
    (_, before: string, _old: string, after: string) => `${before}${version}${after}`,
  );
}

/** The files every package ships at its root, besides package.json. */
export const ROOT_FILES = ["README.md", "LICENSE", "NOTICE"] as const;

/**
 * Build output, local settings and credentials: what a checkout or a build leaves beside the
 * sources, and no package ships. A directory matches anywhere in a path, a file by its name.
 */
const NOT_SHIPPED_DIRS =
  /(^|\/)(build|\.dart_tool|\.gradle|\.kotlin|\.cxx|\.idea|node_modules|Pods|DerivedData|xcuserdata|\.build|\.swiftpm|ephemeral)\//;
const NOT_SHIPPED_FILES =
  /(^|\/)(local\.properties|key\.properties|google-services\.json|GoogleService-Info\.plist|pubspec\.lock|\.flutter-plugins[^/]*|\.DS_Store|\.env(\.[^/]*)?|\.npmrc|[^/]*\.(tgz|iml|jks|keystore|p12|p8|pem|mobileprovision|xcuserstate|tsbuildinfo))$/;

/**
 * What is wrong with a packed package, one line each. `entries` are the tarball's paths
 * (`package/…`), `manifest` its packed package.json, `expected` the package as the workspace has
 * it. It holds package.json, the README, LICENSE and NOTICE, and every single file its `files`
 * names; none of the build output, local settings or credentials; the CLI ships its build only.
 * The manifest is one npm takes as this repository's: the expected name and version, not private,
 * public, its repository and directory, no workspace ranges, a CLI whose commands are in the
 * tarball and are JavaScript.
 */
export function tarballProblems(
  key: PackageKey,
  entries: readonly string[],
  manifest: Record<string, unknown>,
  expected: { readonly name: string; readonly version: string },
): string[] {
  const problems: string[] = [];
  const files = new Set(entries.map((e) => e.replace(/^package\//, "")));
  const has = (path: string) =>
    files.has(path) || [...files].some((f) => f.startsWith(`${path.replace(/\/$/, "")}/`));

  for (const f of ["package.json", ...ROOT_FILES]) {
    if (!files.has(f)) problems.push(`the tarball has no ${f}`);
  }
  if (key !== "cli" && !files.has("saveslot-template.json"))
    problems.push("the tarball has no saveslot-template.json");
  // Every file `files` names, so that npm's own exclusions (such as a nested package-lock.json
  // with some packers) do not drop part of a template unseen. CHANGELOG.md exists only once the
  // package has been versioned.
  const declared = Array.isArray(manifest["files"]) ? (manifest["files"] as unknown[]) : [];
  for (const d of declared) {
    if (typeof d !== "string" || d.startsWith("!") || /[*?[]/.test(d) || d === "CHANGELOG.md")
      continue;
    if (!has(d)) problems.push(`the tarball has nothing of ${d}, which "files" names`);
  }
  for (const f of [...files].sort()) {
    if (NOT_SHIPPED_DIRS.test(f) || NOT_SHIPPED_FILES.test(f)) {
      if (basename(f) !== "debug.keystore") problems.push(`the tarball holds ${f}`);
    } else if (
      key === "cli" &&
      !/^(package\.json|README\.md|LICENSE|NOTICE|CHANGELOG\.md)$/.test(f) &&
      !(f.startsWith("dist/") && f.endsWith(".js"))
    ) {
      problems.push(`the tarball holds ${f}: the CLI ships its build only`);
    }
  }

  if (manifest["name"] !== expected.name)
    problems.push(`the packed package.json is ${String(manifest["name"])}, not ${expected.name}`);
  if (manifest["version"] !== expected.version)
    problems.push(
      `the packed package.json has version ${String(manifest["version"])}, not ${expected.version}`,
    );
  if (manifest["private"] === true) problems.push("the packed package.json is private");
  const publishConfig = manifest["publishConfig"] as Record<string, unknown> | undefined;
  if (publishConfig?.["access"] !== "public")
    problems.push('the packed package.json has no publishConfig.access "public"');
  if (manifest["license"] !== "Apache-2.0")
    problems.push("the packed package.json's license is not Apache-2.0");
  const repository = manifest["repository"] as Record<string, unknown> | undefined;
  if (
    repository?.["url"] !== `git+https://github.com/${REPOSITORY}.git` ||
    repository["directory"] !== key
  )
    problems.push(
      `the packed package.json's repository is not ${REPOSITORY} with directory ${key} (npm checks it against the provenance)`,
    );
  if (JSON.stringify(manifest).includes('"workspace:'))
    problems.push("the packed package.json has a workspace: range");
  const bin = manifest["bin"];
  const commands =
    typeof bin === "string"
      ? [bin]
      : bin !== null && typeof bin === "object"
        ? Object.values(bin as Record<string, unknown>)
        : [];
  if (key === "cli" && commands.length === 0) problems.push("the CLI's package.json has no bin");
  for (const c of commands) {
    const path = String(c).replace(/^\.\//, "");
    if (!files.has(path)) problems.push(`the command ${String(c)} is not in the tarball`);
    if (!path.endsWith(".js"))
      problems.push(
        `the command ${String(c)} is not JavaScript: Node runs no TypeScript from node_modules`,
      );
  }
  return problems;
}

/**
 * The text of the GitHub Release of `version` of package `name`: the npm package and its dist-tag,
 * then the entries of that version's section of `changelog` (a CHANGELOG.md as `changeset version`
 * writes it), without its `###` headings and without the commit each entry begins with.
 */
export function releaseNotes(
  changelog: string,
  name: string,
  version: string,
  distTag: string,
): string {
  const lines = changelog.split("\n");
  const at = lines.indexOf(`## ${version}`);
  const section: string[] = [];
  if (at >= 0) {
    for (const l of lines.slice(at + 1)) {
      if (l.startsWith("## ")) break;
      if (l.startsWith("### ")) continue;
      section.push(l.replace(/^- [0-9a-f]{7,40}: /, "- "));
    }
  }
  const body = section
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  const head = `npm: \`${name}@${version}\` (dist-tag \`${distTag}\`)`;
  return body === "" ? `${head}\n` : `${head}\n\n${body}\n`;
}

/** The project name a smoke test creates; its iOS target and scheme are named after it. */
export const SMOKE_PROJECT = "Smoke";

export interface Step {
  readonly cmd: string;
  readonly args: readonly string[];
  /** Relative to the created project. */
  readonly cwd: string;
}

/**
 * The tool a platform's build needs, and how a project the CLI created from its package is built
 * (or type-checked, where building needs more than the runner has).
 */
export const SMOKE_BUILDS: Readonly<
  Record<Exclude<PackageKey, "cli">, { readonly tool: string; readonly steps: readonly Step[] }>
> = {
  android: {
    tool: "java",
    steps: [
      {
        cmd: "./gradlew",
        args: ["--console=plain", "--no-daemon", "assembleDebug"],
        cwd: ".",
      },
    ],
  },
  ios: {
    tool: "xcodebuild",
    steps: [
      {
        cmd: "xcodebuild",
        args: [
          "-quiet",
          "-project",
          `App/${SMOKE_PROJECT}.xcodeproj`,
          "-scheme",
          SMOKE_PROJECT,
          "-destination",
          "generic/platform=iOS Simulator",
          "-derivedDataPath",
          "DerivedData",
          "build",
          "CODE_SIGNING_ALLOWED=NO",
        ],
        cwd: ".",
      },
    ],
  },
  flutter: {
    tool: "flutter",
    steps: [
      { cmd: "flutter", args: ["analyze", "--suppress-analytics"], cwd: "." },
      { cmd: "flutter", args: ["test", "--suppress-analytics"], cwd: "." },
    ],
  },
  "react-native": {
    tool: "npm",
    steps: [
      { cmd: "npm", args: ["ci", "--no-audit", "--no-fund"], cwd: "." },
      { cmd: "npm", args: ["run", "typecheck"], cwd: "." },
    ],
  },
};

/** The workspace's packages, by key: their npm name, version and directory. */
export function workspace(
  root: string,
): Record<PackageKey, { name: string; version: string; dir: string }> {
  const out = {} as Record<PackageKey, { name: string; version: string; dir: string }>;
  for (const key of PACKAGES) {
    const m = JSON.parse(readFileSync(join(root, key, "package.json"), "utf8")) as {
      name: string;
      version: string;
    };
    out[key] = { name: m.name, version: m.version, dir: key };
  }
  return out;
}

function run(
  cmd: string,
  args: readonly string[],
  cwd: string,
  env: NodeJS.ProcessEnv = process.env,
  inherit = false,
): string {
  const r = spawnSync(cmd, args, {
    cwd,
    env,
    encoding: "utf8",
    stdio: inherit ? "inherit" : "pipe",
    maxBuffer: 256 * 1024 * 1024,
  });
  if (r.error !== undefined) throw new Error(`cannot run ${cmd}: ${r.error.message}`);
  if (r.status !== 0) {
    throw new Error(
      `${cmd} ${args.join(" ")} failed (exit ${r.status}) in ${cwd}${inherit ? "" : `:\n${r.stdout}${r.stderr}`}`,
    );
  }
  return r.stdout ?? "";
}

function onPath(tool: string): boolean {
  return (process.env["PATH"] ?? "")
    .split(delimiter)
    .some((d) => d !== "" && existsSync(join(d, tool)));
}

function keyOf(arg: string | undefined): PackageKey {
  if (arg === undefined || !isPackage(arg))
    throw new Error(`no package ${String(arg)}: one of ${PACKAGES.join(", ")}`);
  return arg;
}

function version(root: string, key: PackageKey): void {
  if (existsSync(join(root, ".changeset", "pre.json")))
    throw new Error(".changeset/pre.json exists: leave pre mode before versioning one package");
  const args = ["exec", "changeset", "version"];
  for (const name of ignoredFor(
    Object.fromEntries(Object.entries(workspace(root)).map(([k, p]) => [k, p.name])) as Record<
      PackageKey,
      string
    >,
    key,
  ))
    args.push("--ignore", name);
  run("pnpm", args, root, process.env, true);
  const p = workspace(root)[key];
  for (const { file, pattern } of EMBEDDED_VERSIONS[key]) {
    const path = join(root, p.dir, file);
    writeFileSync(path, withVersion(readFileSync(path, "utf8"), pattern, p.version));
  }
  console.log(
    `${p.name} is at ${p.version}: open the pull request "chore(release): ${key} ${p.version}"`,
  );
}

function info(root: string, key: PackageKey): void {
  const p = workspace(root)[key];
  console.log(
    [
      `name=${p.name}`,
      `version=${p.version}`,
      `tag=${tagOf(key, p.version)}`,
      `dir=${p.dir}`,
      `dist_tag=${distTagOf(p.version)}`,
    ].join("\n"),
  );
}

/** An npm environment of its own: no user config, cache or token of the machine. */
function cleanNpmEnv(tmp: string): NodeJS.ProcessEnv {
  const npmrc = join(tmp, "npmrc");
  if (!existsSync(npmrc)) writeFileSync(npmrc, "");
  return {
    ...process.env,
    npm_config_cache: join(tmp, "npm-cache"),
    npm_config_userconfig: npmrc,
    npm_config_update_notifier: "false",
    npm_config_audit: "false",
    npm_config_fund: "false",
    NODE_AUTH_TOKEN: "",
    NPM_TOKEN: "",
  };
}

function pack(root: string, key: PackageKey, dest: string): number {
  const p = workspace(root)[key];
  const stale = embeddedVersionProblems(key, p.version, (file) =>
    readFileSync(join(root, p.dir, file), "utf8"),
  );
  if (stale.length > 0) {
    for (const problem of stale) console.error(problem);
    return 1;
  }
  const out = resolve(root, dest);
  mkdirSync(out, { recursive: true });
  const tmp = mkdtempSync(join(tmpdir(), `saveslot-sdks-${key}-pack-`));
  try {
    // npm packs a nested package-lock.json, which a template needs and pnpm leaves out; the CLI's
    // `prepack` builds it first. The tarball is then published as it is (`pnpm publish <tarball>`).
    const json = run(
      "npm",
      ["pack", "--json", "--pack-destination", out],
      join(root, p.dir),
      cleanNpmEnv(tmp),
    );
    const start = json.indexOf("[");
    const [result] = JSON.parse(json.slice(start)) as [{ filename: string }];
    const tarball = join(out, result.filename);
    const entries = run("tar", ["-tzf", tarball], out)
      .split("\n")
      .filter((e) => e !== "" && !e.endsWith("/"));
    const manifest = JSON.parse(
      run("tar", ["-xzOf", tarball, "package/package.json"], out),
    ) as Record<string, unknown>;
    const problems = tarballProblems(key, entries, manifest, p);
    if (problems.length > 0) {
      for (const problem of problems) console.error(problem);
      return 1;
    }
    const sha256 = createHash("sha256").update(readFileSync(tarball)).digest("hex");
    console.error(`packed ${p.name}@${p.version}: ${entries.length} files`);
    for (const e of entries.sort()) console.error(`  ${e.replace(/^package\//, "")}`);
    console.log(`tarball=${tarball}\nsha256=${sha256}`);
    return 0;
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
}

function smoke(root: string, key: PackageKey, tgz: string, build: boolean, keep: boolean): number {
  const p = workspace(root)[key];
  const tarball = resolve(tgz);
  if (!existsSync(tarball)) throw new Error(`${tarball} does not exist`);
  const tmp = mkdtempSync(join(tmpdir(), `saveslot-sdks-${key}-smoke-`));
  const env = cleanNpmEnv(tmp);
  try {
    if (key === "cli") {
      // The CLI as a user gets it: installed from the tarball into an empty project, then run.
      const app = join(tmp, "app");
      mkdirSync(app);
      writeFileSync(join(app, "package.json"), '{ "name": "smoke", "private": true }\n');
      run("npm", ["install", tarball], app, env);
      const bin = join(app, "node_modules", ".bin", "saveslot-connector");
      const shown = run(bin, ["--version"], app, env).trim();
      if (shown !== p.version)
        throw new Error(`saveslot-connector --version printed ${shown}, not ${p.version}`);
      console.log(`saveslot-connector --version: ${shown}`);
      run(bin, ["platforms"], app, env);
      // A project from a platform template of this repository: needs no network.
      run(
        bin,
        [
          "create",
          SMOKE_PROJECT,
          "--platform",
          "android",
          "--from",
          join(root, "android"),
          "--publisher",
          "Example Publisher",
          "--yes",
          "--dir",
          join(tmp, "project"),
        ],
        app,
        env,
      );
      if (!existsSync(join(tmp, "project", "settings.gradle.kts")))
        throw new Error("saveslot-connector create made no Android project");
      console.log("saveslot-connector create made an Android project");
      return 0;
    }

    // A platform package: a project created from the tarball by the CLI of this commit, as a
    // developer creates one, then built with the platform's toolchain.
    const project = join(tmp, "project");
    run(
      process.execPath,
      [
        join(root, "cli", "src", "index.ts"),
        "create",
        SMOKE_PROJECT,
        "--platform",
        key,
        "--from",
        tarball,
        "--publisher",
        "Example Publisher",
        "--yes",
        "--dir",
        project,
      ],
      tmp,
      env,
    );
    console.log(`created ${SMOKE_PROJECT} for ${key} from ${basename(tarball)}`);
    if (!build) {
      console.log("not built (--no-build)");
      return 0;
    }
    const { tool, steps } = SMOKE_BUILDS[key];
    if (!onPath(tool))
      throw new Error(
        `${tool} is not on PATH: building a ${key} project needs it (or pass --no-build)`,
      );
    for (const s of steps) {
      console.log(`$ ${s.cmd} ${s.args.join(" ")}`);
      run(s.cmd, s.args, join(project, s.cwd), env, true);
    }
    console.log(`built the ${key} project`);
    return 0;
  } finally {
    if (keep) console.log(`kept: ${tmp}`);
    else rmSync(tmp, { recursive: true, force: true });
  }
}

function notes(root: string, key: PackageKey, distTag: string): void {
  const p = workspace(root)[key];
  const file = join(root, p.dir, "CHANGELOG.md");
  const changelog = existsSync(file) ? readFileSync(file, "utf8") : "";
  process.stdout.write(releaseNotes(changelog, p.name, p.version, distTag));
}

if (import.meta.main) {
  const root = resolve(import.meta.dirname, "..");
  const args = process.argv.slice(2).filter((a) => !a.startsWith("--"));
  const flags = new Set(process.argv.slice(2).filter((a) => a.startsWith("--")));
  const [command, key, arg] = args;
  try {
    if (command === "version") version(root, keyOf(key));
    else if (command === "info") info(root, keyOf(key));
    else if (command === "pack" && arg !== undefined) process.exit(pack(root, keyOf(key), arg));
    else if (command === "smoke" && arg !== undefined)
      process.exit(smoke(root, keyOf(key), arg, !flags.has("--no-build"), flags.has("--keep")));
    else if (command === "notes" && arg !== undefined) notes(root, keyOf(key), arg);
    else {
      console.error(
        "usage: node scripts/release.ts version|info <package> | pack <package> <dir> | smoke <package> <tgz> [--no-build] [--keep] | notes <package> <dist-tag>",
      );
      process.exit(2);
    }
  } catch (err) {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  }
}
