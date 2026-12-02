// A platform package's template declaration, `saveslot-template.json`: what the CLI asks, what it
// copies, replaces and renames. The CLI knows nothing about any platform beyond this file.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { CliError } from "./errors.ts";
import { check, isRule } from "./validate.ts";

/** Something that applies only when one of `targets` is chosen; always when there is none. */
interface Conditional {
  readonly targets?: readonly string[];
}

export interface Prompt extends Conditional {
  /** The value's name, used as `{{name}}`. */
  readonly name: string;
  /** The option that gives it, e.g. `--package`. */
  readonly flag: string;
  readonly message: string;
  /** A short name for a summary line, e.g. `Kotlin`; the value's name by default. */
  readonly label?: string;
  /** May use other values: `com.example.{{projectSlug}}`. No default: the answer is required. */
  readonly default?: string;
  /** A built-in rule's name, or a regular expression. */
  readonly validate?: string;
  /**
   * A setting most projects keep at its default (a build tool's version, say): not asked one by
   * one unless the user chooses to customize them.
   */
  readonly advanced?: boolean;
}

export interface Replace extends Conditional {
  /** Globs of the files to change, relative to the project. */
  readonly files: readonly string[];
  /** Text that must appear at least once in those files. */
  readonly from: string;
  readonly to: string;
}

export interface Rename extends Conditional {
  readonly from: string;
  readonly to: string;
}

/** One of the things a template can build for (Flutter: android, ios, web, …). */
export interface Target {
  readonly value: string;
  readonly label: string;
  /** What belongs to it alone: left out of the project when it is not chosen. */
  readonly paths: readonly string[];
}

export interface Targets {
  /** The value's name: `{{name}}` is the chosen targets, comma-separated. */
  readonly name: string;
  readonly flag: string;
  readonly message: string;
  readonly choices: readonly Target[];
  /** Chosen when the user does not choose. */
  readonly default: readonly string[];
}

export interface Declaration {
  readonly platform: string;
  readonly displayName: string;
  readonly prompts: readonly Prompt[];
  /** What the template can build for; none when it builds for one thing only. */
  readonly targets: Targets | undefined;
  readonly template: {
    /** The template's directory in the package; its contents become the project's root. */
    readonly root: string;
    readonly include: readonly string[];
    readonly exclude: readonly string[];
  };
  readonly replace: readonly Replace[];
  readonly rename: readonly Rename[];
  /** Lines for the project's `.gitignore`, beside `node_modules/`. */
  readonly gitignore: readonly string[];
  readonly next: readonly string[];
}

export const DECLARATION_FILE = "saveslot-template.json";

/** Whether something applies, given the chosen targets. */
export function applies(c: Conditional, chosen: readonly string[]): boolean {
  return c.targets === undefined || c.targets.some((t) => chosen.includes(t));
}

/** Reads and checks the declaration in a package directory. */
export function readDeclaration(dir: string): Declaration {
  const path = join(dir, DECLARATION_FILE);
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(path, "utf8"));
  } catch (e) {
    throw new CliError(`cannot read ${path}: ${(e as Error).message}`);
  }
  const bad = (what: string) => new CliError(`${path}: ${what}`);
  if (!isObject(raw)) throw bad("not a JSON object");
  const text = (o: Record<string, unknown>, key: string, where: string): string => {
    const v = o[key];
    if (typeof v !== "string" || v === "") throw bad(`${where}.${key} must be text`);
    return v;
  };
  const texts = (v: unknown, where: string): string[] => {
    if (v === undefined) return [];
    if (!Array.isArray(v) || v.some((s) => typeof s !== "string")) {
      throw bad(`${where} must be a list of text`);
    }
    return v as string[];
  };
  const list = (v: unknown, where: string): Record<string, unknown>[] => {
    if (v === undefined) return [];
    if (!Array.isArray(v) || !v.every(isObject)) throw bad(`${where} must be a list of objects`);
    return v as Record<string, unknown>[];
  };

  let targets: Targets | undefined;
  if (raw["targets"] !== undefined) {
    const t = raw["targets"];
    if (!isObject(t)) throw bad("targets must be an object");
    const choices = list(t["choices"], "targets.choices").map((c, i) => ({
      value: text(c, "value", `targets.choices[${i}]`),
      label: text(c, "label", `targets.choices[${i}]`),
      paths: texts(c["paths"], `targets.choices[${i}].paths`),
    }));
    if (choices.length === 0) throw bad("targets.choices must list the targets");
    const flag = text(t, "flag", "targets");
    if (!/^--[a-z][a-z0-9-]*$/.test(flag)) throw bad("targets.flag must look like --name");
    const defaults = texts(t["default"], "targets.default");
    for (const d of defaults) {
      if (!choices.some((c) => c.value === d))
        throw bad(`targets.default names ${d}, not a choice`);
    }
    if (defaults.length === 0) throw bad("targets.default must choose at least one target");
    targets = {
      name: text(t, "name", "targets"),
      flag,
      message: text(t, "message", "targets"),
      choices,
      default: defaults,
    };
  }
  const known = new Set(targets?.choices.map((c) => c.value) ?? []);
  const condition = (o: Record<string, unknown>, where: string): Conditional => {
    if (o["targets"] === undefined) return {};
    const named = texts(o["targets"], `${where}.targets`);
    for (const t of named)
      if (!known.has(t)) throw bad(`${where}.targets names ${t}, not a target`);
    return { targets: named };
  };

  const prompts = list(raw["prompts"], "prompts").map((p, i): Prompt => {
    const where = `prompts[${i}]`;
    const flag = text(p, "flag", where);
    if (!/^--[a-z][a-z0-9-]*$/.test(flag)) throw bad(`${where}.flag must look like --name`);
    const validate = p["validate"] === undefined ? undefined : text(p, "validate", where);
    if (validate !== undefined && !isRule(validate)) {
      try {
        new RegExp(validate);
      } catch {
        throw bad(`${where}.validate is neither a built-in rule nor a regular expression`);
      }
    }
    // A default may be empty: an optional setting (a signing team, say) left unset.
    const defaultValue = p["default"];
    if (defaultValue !== undefined && typeof defaultValue !== "string") {
      throw bad(`${where}.default must be text`);
    }
    const advanced = p["advanced"];
    if (advanced !== undefined && typeof advanced !== "boolean") {
      throw bad(`${where}.advanced must be true or false`);
    }
    return {
      name: text(p, "name", where),
      flag,
      message: text(p, "message", where),
      ...(p["label"] === undefined ? {} : { label: text(p, "label", where) }),
      ...(defaultValue === undefined ? {} : { default: defaultValue }),
      ...(validate === undefined ? {} : { validate }),
      ...(advanced === true ? { advanced } : {}),
      ...condition(p, where),
    };
  });
  for (const p of prompts) {
    if (p.advanced === true && p.default === undefined) {
      throw bad(`${p.flag} is advanced, so it needs a default`);
    }
  }
  const template = raw["template"];
  if (!isObject(template)) throw bad("template must be an object");
  const include = texts(template["include"], "template.include");
  if (include.length === 0) throw bad("template.include must list what the template holds");
  const root = template["root"] === undefined ? "" : text(template, "root", "template");
  if (root.startsWith("/") || root.split("/").includes("..")) {
    throw bad("template.root must be a directory inside the package");
  }
  const declaration: Declaration = {
    platform: text(raw, "platform", "declaration"),
    displayName: text(raw, "displayName", "declaration"),
    prompts,
    targets,
    template: {
      root: root.replace(/\/+$/, ""),
      include,
      exclude: texts(template["exclude"], "template.exclude"),
    },
    replace: list(raw["replace"], "replace").map((r, i) => {
      const where = `replace[${i}]`;
      const files = texts(r["files"], `${where}.files`);
      if (files.length === 0) throw bad(`${where}.files must list files`);
      const to = r["to"];
      if (typeof to !== "string") throw bad(`${where}.to must be text`);
      return { files, from: text(r, "from", where), to, ...condition(r, where) };
    }),
    rename: list(raw["rename"], "rename").map((r, i) => {
      const where = `rename[${i}]`;
      const from = text(r, "from", where);
      const to = text(r, "to", where);
      for (const [key, path] of [
        ["from", from],
        ["to", to],
      ] as const) {
        if (!insideProject(path)) throw bad(`${where}.${key} must be a path inside the project`);
      }
      return { from, to, ...condition(r, where) };
    }),
    gitignore: texts(raw["gitignore"], "gitignore"),
    next: texts(raw["next"], "next"),
  };
  // A default must pass its own rule, or `--yes` would make a project that fails validation.
  for (const p of prompts) {
    if (p.default !== undefined && !p.default.includes("{{")) {
      const problem = check(p.validate, p.default);
      if (problem !== undefined) throw bad(`the default of ${p.flag} ${problem}`);
    }
  }
  return declaration;
}

function isObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/**
 * Whether `path` stays inside the directory it is relative to: not empty, not absolute, and with
 * no `..` segment. A rename moves and deletes files, so it must not reach outside the project.
 */
export function insideProject(path: string): boolean {
  if (path.trim() === "" || path.startsWith("/") || /^[A-Za-z]:/.test(path)) return false;
  return !path.split(/[\\/]/).includes("..");
}
