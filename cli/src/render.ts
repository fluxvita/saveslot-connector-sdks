// Copying the template into the project, then its replacements and renames.

import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmdirSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { applies, type Declaration, insideProject } from "./declaration.ts";
import { CliError } from "./errors.ts";
import { matchesAny } from "./glob.ts";
import { render, type Values } from "./values.ts";

/** Never part of a template, whatever it includes. */
const NEVER = ["node_modules/**", ".git/**", "**/.DS_Store"];

/** Every file under `root`, relative, with `/` separators; node_modules and .git are skipped. */
export function listFiles(root: string, dir = ""): string[] {
  const out: string[] = [];
  for (const entry of readdirSync(join(root, dir), { withFileTypes: true })) {
    const rel = dir === "" ? entry.name : `${dir}/${entry.name}`;
    if (entry.name === "node_modules" || entry.name === ".git") continue;
    if (entry.isDirectory()) out.push(...listFiles(root, rel));
    else if (entry.isFile()) out.push(rel);
  }
  return out.sort();
}

/** The template's directory in the package. */
function templateRoot(packageDir: string, d: Declaration): string {
  return d.template.root === "" ? packageDir : join(packageDir, d.template.root);
}

/**
 * The template's files a project is made of, relative to its root: what it includes and does not
 * exclude, less the paths of targets not chosen.
 */
export function templateFiles(
  packageDir: string,
  d: Declaration,
  chosen: readonly string[],
): string[] {
  const root = templateRoot(packageDir, d);
  if (!existsSync(root))
    throw new CliError(`the template's root ${d.template.root} does not exist`);
  const left = (d.targets?.choices ?? [])
    .filter((t) => !chosen.includes(t.value))
    .flatMap((t) => t.paths);
  const files = listFiles(root).filter(
    (f) =>
      matchesAny(d.template.include, f) &&
      !matchesAny(d.template.exclude, f) &&
      !matchesAny(left, f) &&
      !matchesAny(NEVER, f),
  );
  if (files.length === 0) throw new CliError("the template's include matches no file");
  return files;
}

/**
 * Copies the template's files from the package into the project; returns how many. Paths are
 * relative to the template's root; a target not chosen leaves its paths out.
 */
export function copyTemplate(
  packageDir: string,
  projectDir: string,
  d: Declaration,
  chosen: readonly string[],
): number {
  const root = templateRoot(packageDir, d);
  const files = templateFiles(packageDir, d, chosen);
  for (const f of files) {
    const from = join(root, f);
    const to = join(projectDir, f);
    mkdirSync(dirname(to), { recursive: true });
    copyFileSync(from, to);
    // Keep the executable bit (gradlew).
    chmodSync(to, statSync(from).mode & 0o777);
  }
  return files.length;
}

/**
 * The replacements that apply, done in one pass over each file: every place the texts of the
 * file's rules appear is replaced at once, the longest text first where two start at the same
 * place, and what a replacement writes is never searched again. So one value can be the prefix of
 * another (`com.example` and `com.example.demo`) and a value the user gives can hold a template
 * text (a package named `com.acme.demo`) without one rule rewriting another's result. Each rule
 * must find its text at least once.
 */
export function applyReplacements(
  projectDir: string,
  d: Declaration,
  values: Values,
  chosen: readonly string[] = [],
): void {
  const rules = d.replace
    .map((rule, index) => ({ rule, index }))
    .filter(({ rule }) => applies(rule, chosen))
    .map(({ rule, index }) => ({ index, rule, to: render(rule.to, values) }));
  const found = new Map<number, number>(rules.map((r) => [r.index, 0]));
  for (const f of listFiles(projectDir)) {
    const here = rules.filter((r) => matchesAny(r.rule.files, f));
    if (here.length === 0) continue;
    const path = join(projectDir, f);
    const text = readFileSync(path, "utf8");
    // Longest first: the alternation takes the first that matches at a place.
    const ordered = [...here].sort((a, b) => b.rule.from.length - a.rule.from.length);
    // One replacement per text; every rule with that text counts what it finds.
    const byText = new Map<string, (typeof ordered)[number]>();
    for (const r of ordered) if (!byText.has(r.rule.from)) byText.set(r.rule.from, r);
    const pattern = new RegExp([...byText.keys()].map(escapeRegExp).join("|"), "g");
    let count = 0;
    const out = text.replace(pattern, (match) => {
      const r = byText.get(match);
      if (r === undefined) return match;
      for (const same of here) {
        if (same.rule.from === match) found.set(same.index, (found.get(same.index) ?? 0) + 1);
      }
      count++;
      return r.to;
    });
    if (count > 0) writeFileSync(path, out);
  }
  for (const r of rules) {
    if (found.get(r.index) === 0) {
      throw new CliError(
        `the template's replace[${r.index}] finds "${r.rule.from}" in none of ${r.rule.files.join(", ")}: ` +
          "the template and its declaration disagree",
      );
    }
  }
}

/** The renames that apply, in order; directories left empty by a rename are removed. */
export function applyRenames(
  projectDir: string,
  d: Declaration,
  values: Values,
  chosen: readonly string[] = [],
): void {
  d.rename.forEach((rule, i) => {
    if (!applies(rule, chosen)) return;
    const from = render(rule.from, values);
    const to = render(rule.to, values);
    // Checked again once filled in: a value could hold `..`.
    for (const path of [from, to]) {
      const inside = relative(projectDir, resolve(projectDir, path));
      if (!insideProject(path) || inside === "" || !insideProject(inside)) {
        throw new CliError(
          `the template's rename[${i}]: ${path} must be a path inside the project`,
        );
      }
    }
    if (from === to) return;
    const source = join(projectDir, from);
    const target = join(projectDir, to);
    if (!existsSync(source))
      throw new CliError(`the template's rename[${i}]: ${from} does not exist`);
    // Through a name of its own, so the target may be inside the source (com/example/demo →
    // com/example/demo/app) or one of its parents (→ com/example).
    const aside = join(projectDir, `.saveslot-connector-rename-${i}`);
    renameSync(source, aside);
    // Remove the directories the move emptied, up to the project.
    for (
      let dir = dirname(source);
      dir.startsWith(projectDir) && dir !== projectDir;
      dir = dirname(dir)
    ) {
      if (readdirSync(dir).length > 0) break;
      rmdirSync(dir);
    }
    if (existsSync(target)) throw new CliError(`the template's rename[${i}]: ${to} exists already`);
    mkdirSync(dirname(target), { recursive: true });
    renameSync(aside, target);
  });
}

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}
