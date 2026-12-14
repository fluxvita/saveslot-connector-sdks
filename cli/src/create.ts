// `saveslot-connector create <name> --platform <platform>`: a connector project from a platform package's
// template. Everything happens in a staging directory beside the target, so nothing half-made is
// left when a step fails, and the paths npm records relative to the project stay right once the
// staging directory becomes the project.

import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmdirSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, relative, resolve } from "node:path";
import type { Args } from "./args.ts";
import { applies, readDeclaration } from "./declaration.ts";
import { usage } from "./errors.ts";
import { findPlatform, PLATFORMS } from "./platforms.ts";
import { applyRenames, applyReplacements, copyTemplate, templateFiles } from "./render.ts";
import { besideCli, install, installSpec } from "./source.ts";
import { Cancelled, paint, type Question, tagged, Ui } from "./ui.ts";
import { check } from "./validate.ts";
import { packageSegment, render, slug, snake } from "./values.ts";

/** Options every platform takes; the rest come from the template's questions. */
const COMMON = [
  "platform",
  "from",
  "dir",
  "display-name",
  "publisher",
  "connector-id",
  "yes",
  "help",
];

export async function create(args: Args): Promise<void> {
  // Relative paths are relative to where the command was run.
  const base = process.env["INIT_CWD"] ?? process.cwd();
  const option = (name: string) => args.options.get(name);
  const ui = new Ui(option("yes") === "true");
  let staging: string | undefined;
  const cleanUp = () => {
    if (staging !== undefined) rmSync(staging, { recursive: true, force: true });
    staging = undefined;
  };
  const onSignal = () => {
    cleanUp();
    process.stdout.write("\n");
    tagged("info", "Cancelled: nothing was created.");
    process.exit(130);
  };
  process.once("SIGINT", onSignal);
  try {
    if (args.positionals.length > 1)
      throw usage(`one project name, not ${args.positionals.join(" ")}`);
    // Only what has no default is asked first; the rest is shown with its defaults, and asked one
    // by one only when the user chooses to customize it.
    const projectName = await ui.text({
      flag: "<name>",
      message: "Project name",
      given: args.positionals[0],
      default: undefined,
      validate: "projectName",
    });
    const from = option("from");
    const platformName = await ui.select(
      { flag: "--platform", message: "Platform", given: option("platform") },
      // Usable platforms first: the arrow keys cannot move past a disabled choice, so the ones
      // still to come go last.
      PLATFORMS.map((pl) => {
        const usable = pl.available || from !== undefined || besideCli(pl) !== undefined;
        return {
          value: pl.name,
          label: pl.displayName,
          hint: usable ? pl.packageName : "coming soon",
          disabled: !usable,
        };
      }).sort((a, b) => Number(a.disabled) - Number(b.disabled)),
    );
    const platform = findPlatform(platformName);
    if (platform === undefined)
      throw usage(`--platform must be one of ${PLATFORMS.map((pl) => pl.name).join(", ")}`);
    if (!platform.available && from === undefined && besideCli(platform) === undefined) {
      throw usage(
        `${platform.displayName} has no package yet; give its template with --from <directory>`,
      );
    }

    const publisher = await ui.text({
      flag: "--publisher",
      message: "Publisher",
      given: option("publisher"),
      default: undefined,
      validate: "plainText",
    });

    const target = resolve(base, option("dir") ?? projectName);
    if (existsSync(target) && readdirSync(target).length > 0) {
      throw usage(`${shown(base, target)} exists and is not empty`);
    }
    staging = join(dirname(target), `.${basename(target)}.saveslot-connector-${process.pid}`);
    mkdirSync(staging, { recursive: true });
    const projectSlug = slug(projectName);
    writeFileSync(
      join(staging, "package.json"),
      `${JSON.stringify({ name: projectSlug, version: "0.0.0", private: true }, null, 2)}\n`,
    );

    const source = installSpec(from, platform, base, staging);
    const sourceShown = source.shown.startsWith("/")
      ? tilde(shown(base, source.shown))
      : source.shown;
    const into = staging;
    const { installed, declaration } = ui.step(
      `Installing the ${platform.displayName} template from ${sourceShown}`,
      () => {
        const installed = install(into, source.spec);
        return { installed, declaration: readDeclaration(installed.dir) };
      },
    );
    if (declaration.platform !== platform.name) {
      throw usage(`${sourceShown} is a template for ${declaration.platform}, not ${platform.name}`);
    }
    const known = new Set([
      ...COMMON,
      ...declaration.prompts.map((q) => q.flag.slice(2)),
      ...(declaration.targets === undefined ? [] : [declaration.targets.flag.slice(2)]),
    ]);
    const unknown = [...args.options.keys()].filter((k) => !known.has(k));
    if (unknown.length > 0) {
      throw usage(`unknown option ${unknown.map((k) => `--${k}`).join(", ")} for ${platform.name}`);
    }

    const values = new Map<string, string>([
      ["projectName", projectName],
      ["projectSlug", projectSlug],
      ["projectPackage", packageSegment(projectName)],
      ["projectSnake", snake(projectName)],
      ["platform", platform.name],
      ["packageName", installed.name],
      ["dir", shown(base, target)],
      ["publisher", publisher],
    ]);
    type Prompt = (typeof declaration.prompts)[number];
    const question = (q: Prompt, from: ReadonlyMap<string, string>) => ({
      flag: q.flag,
      message: q.message,
      given: option(q.flag.slice(2)),
      default: q.default === undefined ? undefined : render(q.default, from),
      validate: q.validate,
    });
    // The questions with a default, in the order they are asked when customizing. The manifest's
    // id is asked on its own: usually the package name, but not always (one connector on several
    // platforms keeps one ID).
    const displayName = (from: ReadonlyMap<string, string>) => ({
      flag: "--display-name",
      message: "Display name",
      given: option("display-name"),
      default: from.get("projectName"),
      validate: "displayName",
    });
    const connectorId = (from: ReadonlyMap<string, string>) => ({
      flag: "--connector-id",
      message: "Connector ID (how saveslot knows this connector; usually the package name)",
      given: option("connector-id"),
      default: from.get("package") ?? `com.example.${from.get("projectPackage")}`,
      validate: "connectorId",
    });
    const setPrompt = (q: Prompt, value: string) => {
      values.set(q.name, value);
      if (q.name === "package") values.set("packagePath", value.replaceAll(".", "/"));
    };

    // What the template builds for (Flutter: android, ios, web, …), when it builds for several.
    const targets = declaration.targets;
    const targetChoices = (targets?.choices ?? []).map((c) => ({ value: c.value, label: c.label }));
    const targetsGiven = targets === undefined ? undefined : option(targets.flag.slice(2));
    let chosen: string[] = [];
    if (targets !== undefined) {
      chosen =
        targetsGiven === undefined
          ? [...targets.default]
          : await ui.multiselect(
              { flag: targets.flag, message: targets.message, given: targetsGiven },
              targetChoices,
              targets.default,
            );
    }
    let prompts = declaration.prompts.filter((q) => applies(q, chosen));
    for (const q of prompts.filter((q) => q.default === undefined)) {
      setPrompt(q, await ui.text(question(q, values)));
    }

    // Everything else, with its defaults: one line each, the build settings packed together.
    const preview = new Map(values);
    const rows: [string, string][] = [];
    const packed: [string, string][] = [];
    if (targets !== undefined) {
      rows.push([short(targets.message), chosen.map((v) => label(targetChoices, v)).join(", ")]);
    }
    // A default can fail its rule once filled in (a project named `Package` gives the package
    // `com.example.package`, a keyword): on a terminal that question is asked now, with the
    // reason; without one it stops the CLI, naming the option to give.
    const answered = new Set<string>();
    const take = async (row: [string, string][], name: string, q: Question, shownAs: string) => {
      let value: string;
      try {
        value = ui.unasked(q);
      } catch (e) {
        if (!ui.interactive || q.given !== undefined) throw e;
        ui.warn(
          `The default ${q.default} ${check(q.validate, q.default ?? "") ?? "is not valid"}.`,
        );
        value = await ui.text({ ...q, default: undefined });
        answered.add(name);
      }
      preview.set(name, value);
      row.push([shownAs, value]);
    };
    await take(rows, "displayName", displayName(preview), "Display name");
    for (const q of prompts.filter((q) => q.default !== undefined && q.advanced !== true)) {
      await take(rows, q.name, question(q, preview), q.label ?? short(q.message));
    }
    await take(rows, "connectorId", connectorId(preview), "Connector ID");
    for (const q of prompts.filter((q) => q.default !== undefined && q.advanced === true)) {
      await take(packed, q.name, question(q, preview), q.label ?? q.name);
    }

    if (await ui.confirm("Customize the defaults?", false, ui.defaults(rows, packed))) {
      if (targets !== undefined) {
        chosen = await ui.multiselect(
          { flag: targets.flag, message: targets.message, given: targetsGiven },
          targetChoices,
          chosen,
        );
        values.set(targets.name, chosen.join(","));
        prompts = declaration.prompts.filter((q) => applies(q, chosen));
        for (const q of prompts.filter((q) => q.default === undefined && !values.has(q.name))) {
          setPrompt(q, await ui.text(question(q, values)));
        }
      }
      // What was asked already, because its default failed, keeps its answer.
      const ask = async (name: string, q: Question) =>
        answered.has(name) ? (preview.get(name) ?? "") : await ui.text(q);
      values.set("displayName", await ask("displayName", displayName(values)));
      for (const q of prompts.filter((q) => q.default !== undefined && q.advanced !== true)) {
        setPrompt(q, await ask(q.name, question(q, values)));
      }
      values.set("connectorId", await ask("connectorId", connectorId(values)));
      for (const q of prompts.filter((q) => q.default !== undefined && q.advanced === true)) {
        setPrompt(q, await ask(q.name, question(q, values)));
      }
    } else {
      if (targets !== undefined) values.set(targets.name, chosen.join(","));
      for (const [name, value] of preview) {
        if (!values.has(name)) values.set(name, value);
      }
      const pkg = values.get("package");
      if (pkg !== undefined) values.set("packagePath", pkg.replaceAll(".", "/"));
    }

    const copied = ui.step("Copying the template", () => {
      const files = templateFiles(installed.dir, declaration, chosen);
      const count = copyTemplate(installed.dir, into, declaration, chosen);
      // A template with a package.json of its own (React Native) is an npm project: that file
      // is the project's, and the platform package was needed only to create it.
      if (files.includes("package.json")) {
        rmSync(join(into, "node_modules"), { recursive: true, force: true });
        if (!files.includes("package-lock.json"))
          rmSync(join(into, "package-lock.json"), { force: true });
      }
      return count;
    });
    ui.step(`Applying your settings to ${copied} files`, () => {
      applyReplacements(into, declaration, values, chosen);
      applyRenames(into, declaration, values, chosen);
      writeGitignore(into, ["node_modules/", ...declaration.gitignore]);
    });
    const git = spawnSync("git", ["init", "-q"], { cwd: into });
    if (existsSync(target)) rmdirSync(target);
    renameSync(into, target);
    staging = undefined;
    if (git.status !== 0) ui.warn("git init failed: the project is not a git repository yet.");
    ui.info(
      `Created ${paint("bold", values.get("displayName") ?? projectName)} for ${platform.displayName} in ${paint("cyan", dotted(values.get("dir") ?? ""))}`,
    );
    ui.list(
      "Next steps:",
      declaration.next.map((step) => highlight(render(step, values))),
    );
  } catch (e) {
    cleanUp();
    if (e instanceof Cancelled) {
      tagged("info", e.message);
      e.shown = true;
    }
    throw e;
  } finally {
    process.removeListener("SIGINT", onSignal);
  }
}

/** A question's message up to its explanation in parentheses: `Connector ID`. */
function short(message: string): string {
  return message.split(" (")[0] ?? message;
}

/** A relative path as `./Health`, so it reads as a path. */
function dotted(path: string): string {
  return path.startsWith(".") || path.startsWith("/") ? path : `./${path}`;
}

/** A choice's label. */
function label(choices: readonly { value: string; label: string }[], value: string): string {
  return choices.find((c) => c.value === value)?.label ?? value;
}

/** A command in a next step (`cd …`, a file path) stands out. */
function highlight(step: string): string {
  if (step.startsWith("cd ")) return paint("cyan", step);
  return step.replace(/([\w./-]+\/[\w.-]+\.\w+|[\w-]+\.toml)/g, (m) => paint("cyan", m));
}

/** The home directory as `~`. */
function tilde(path: string): string {
  const home = homedir();
  return path === home || path.startsWith(`${home}/`) ? `~${path.slice(home.length)}` : path;
}

/** A path as the user would type it: relative to where the command ran, or absolute if shorter. */
function shown(base: string, path: string): string {
  const rel = relative(base, path) || ".";
  return rel.length <= path.length ? rel : path;
}

/** The project's .gitignore: the template's lines, then any of `lines` it lacks. */
function writeGitignore(dir: string, lines: readonly string[]): void {
  const path = join(dir, ".gitignore");
  const have = existsSync(path) ? readFileSync(path, "utf8").split(/\r?\n/) : [];
  const add = lines.filter((l) => !have.includes(l));
  const text = [...have.filter((l, i) => l !== "" || i < have.length - 1), ...add].join("\n");
  writeFileSync(path, `${text}\n`);
}
