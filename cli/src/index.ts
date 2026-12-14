#!/usr/bin/env node
// saveslot-connector: creates a saveslot connector project from a platform package's template.
// `saveslot source …` forwards here.

import { readFileSync } from "node:fs";
import { stderr } from "node:process";
import { parseArgs } from "./args.ts";
import { create } from "./create.ts";
import { CliError } from "./errors.ts";
import { PLATFORMS } from "./platforms.ts";
import { besideCli } from "./source.ts";
import { paint, tagged } from "./ui.ts";

const title = (s: string) => paint("bold", s);
const cmd = (s: string) => paint("cyan", s);
const dim = (s: string) => paint("dim", s);

function help(): string {
  const option = (name: string, text: string) => `  ${cmd(name.padEnd(24))}${text}`;
  return [
    "",
    `${paint(["bgCyan", "black", "bold"], " saveslot-connector ")}  ${dim("Create saveslot connector projects")}`,
    "",
    title("Usage"),
    `  ${cmd("saveslot-connector create")} ${dim("<name>")} ${cmd("--platform")} ${dim("<platform>")} ${dim("[options]")}`,
    `  ${cmd("saveslot-connector platforms")}`,
    "",
    title("Options of create"),
    option("--platform <name>", PLATFORMS.map((pl) => pl.name).join(", ")),
    option("--from <source>", "Another template: a directory or a .tgz (relative to here),"),
    option("", "or a version of the platform package"),
    option("", dim("Default: the platform's template beside saveslot-connector, else npm")),
    option("--dir <path>", `Where to create the project ${dim("(default: ./<name>)")}`),
    option("--display-name <text>", `What users see ${dim("(default: the project name)")}`),
    option("--publisher <text>", "Who publishes the connector"),
    option(
      "--connector-id <id>",
      `How saveslot knows the connector ${dim("(default: the package name)")}`,
    ),
    option("-y, --yes", "Take the default of every question not answered by an option"),
    `  ${dim("Each platform adds its own options (Android: --package, --min-sdk, …; iOS: --bundle-id, --target, …).")}`,
    "",
    title("Examples"),
    `  ${dim("$")} saveslot-connector create Health --platform android`,
    `  ${dim("$")} saveslot-connector create Health --platform android --publisher Acme --package com.acme.health --yes`,
    "",
  ].join("\n");
}

async function main(argv: readonly string[]): Promise<number> {
  const args = parseArgs(argv);
  if (args.options.get("version") === "true") {
    const pkg = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")) as {
      version: string;
    };
    process.stdout.write(`${pkg.version}\n`);
    return 0;
  }
  if (
    args.command === undefined ||
    args.command === "help" ||
    args.options.get("help") === "true"
  ) {
    process.stdout.write(`${help()}\n`);
    return 0;
  }
  switch (args.command) {
    case "create":
      await create(args);
      return 0;
    case "platforms": {
      process.stdout.write("\n");
      const nameWidth = Math.max(...PLATFORMS.map((pl) => pl.name.length)) + 2;
      const labelWidth = Math.max(...PLATFORMS.map((pl) => pl.displayName.length)) + 2;
      for (const pl of PLATFORMS) {
        const ready = pl.available || besideCli(pl) !== undefined;
        const mark = ready ? paint("green", "●") : dim("○");
        const state = ready ? "" : dim("  coming soon");
        process.stdout.write(
          `  ${mark} ${cmd(pl.name.padEnd(nameWidth))}${pl.displayName.padEnd(labelWidth)}${dim(pl.packageName)}${state}\n`,
        );
      }
      process.stdout.write("\n");
      return 0;
    }
    default:
      throw new CliError(`unknown command ${args.command}`, 2);
  }
}

main(process.argv.slice(2)).then(
  (code) => process.exit(code),
  (e: unknown) => {
    const error = e instanceof CliError ? e : undefined;
    if (error?.shown !== true) {
      const message =
        e instanceof Error ? (error === undefined ? (e.stack ?? e.message) : e.message) : String(e);
      tagged("error", message);
      if (error?.exitCode === 2)
        stderr.write(`        ${paint("dim", "See saveslot-connector --help", stderr)}\n`);
    }
    process.exit(error?.exitCode ?? 1);
  },
);
