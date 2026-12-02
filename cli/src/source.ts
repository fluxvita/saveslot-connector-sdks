// Where the template comes from (`--from`), and installing it into the new project.
//
// `--from` takes what `npm install` takes:
// - a directory or a tarball, relative to where the command runs (`./android`, `../x.tgz`): it is
//   recorded in the project's package.json as a `file:` path relative to the project;
// - a version or range of the platform package (`1.2.0`, `^1`);
// - nothing: the platform's template beside the CLI (`../android` from the CLI's directory, as in
//   this repository), or else the platform package's latest version.
// Either way the SDK ends up under the project's node_modules/, and the project refers to it by a
// relative path: the project looks the same whatever it was made from.

import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { delimiter, dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { DECLARATION_FILE } from "./declaration.ts";
import { CliError } from "./errors.ts";
import type { Platform } from "./platforms.ts";

export interface InstallSpec {
  /** What `npm install` is given. */
  readonly spec: string;
  /** How the source is shown to the user. */
  readonly shown: string;
}

/** The install spec for `--from`, as seen from the project directory `projectDir`. */
export function installSpec(
  from: string | undefined,
  platform: Platform,
  base: string,
  projectDir: string,
): InstallSpec {
  if (from === undefined || from === "") {
    const beside = besideCli(platform);
    if (beside !== undefined) return { spec: fileSpec(projectDir, beside), shown: beside };
    return { spec: `${platform.packageName}@latest`, shown: `${platform.packageName}@latest` };
  }
  if (looksLikePath(from) || existsSync(resolve(base, from))) {
    const absolute = resolve(base, from);
    if (!existsSync(absolute)) throw new CliError(`--from ${from}: ${absolute} does not exist`, 2);
    return { spec: fileSpec(projectDir, absolute), shown: from };
  }
  return { spec: `${platform.packageName}@${from}`, shown: `${platform.packageName}@${from}` };
}

/** The platform's template directory beside the CLI's own directory, if there is one. */
export function besideCli(platform: Platform): string | undefined {
  const cliDir = resolve(dirname(fileURLToPath(import.meta.url)), "..");
  const dir = resolve(cliDir, "..", platform.name);
  return existsSync(join(dir, DECLARATION_FILE)) ? dir : undefined;
}

/**
 * `file:` and a path relative to the project, with `/` on every system, so package.json is the
 * same wherever it was made. Both ends are real paths, as npm resolves them: a directory reached
 * through a symbolic link (`/var` → `/private/var` on macOS) would otherwise give a wrong path.
 */
function fileSpec(projectDir: string, absolute: string): string {
  let rel = relative(realpathSync(projectDir), realpathSync(absolute)).split(sep).join("/");
  if (!rel.startsWith(".")) rel = `./${rel}`;
  return `file:${rel}`;
}

function looksLikePath(from: string): boolean {
  return (
    from.startsWith(".") ||
    isAbsolute(from) ||
    from.startsWith("~") ||
    from.includes("/") ||
    from.includes("\\") ||
    from.endsWith(".tgz")
  );
}

/**
 * Installs the spec into `projectDir` (which holds a package.json) and returns the installed
 * package's directory and name.
 */
export function install(projectDir: string, spec: string): { dir: string; name: string } {
  const npm = process.platform === "win32" ? "npm.cmd" : "npm";
  const result = spawnSync(
    npm,
    ["install", "--save", "--no-audit", "--no-fund", "--loglevel=error", spec],
    {
      cwd: projectDir,
      encoding: "utf8",
      shell: process.platform === "win32",
      // npm runs on the same Node as this CLI, whatever comes first on PATH.
      env: {
        ...process.env,
        PATH: `${dirname(process.execPath)}${delimiter}${process.env["PATH"] ?? ""}`,
      },
    },
  );
  if (result.error !== undefined) throw new CliError(`cannot run npm: ${result.error.message}`);
  if (result.status !== 0) {
    throw new CliError(`npm install ${spec} failed:\n${(result.stderr || result.stdout).trim()}`);
  }
  const manifest = JSON.parse(readFileSync(join(projectDir, "package.json"), "utf8")) as {
    dependencies?: Record<string, string>;
  };
  const names = Object.keys(manifest.dependencies ?? {});
  if (names.length !== 1 || names[0] === undefined) {
    throw new CliError(`npm install ${spec} left ${names.length} dependencies; expected one`);
  }
  const dir = realpathSync(join(projectDir, "node_modules", names[0]));
  if (!existsSync(join(dir, DECLARATION_FILE))) {
    throw new CliError(`${names[0]} has no ${DECLARATION_FILE}: it is not a platform package`);
  }
  return { dir, name: names[0] };
}
