// Command-line arguments: a command, positionals, and `--name value` / `--name=value` options.
// Which options a command takes depends on the template it reads, so options are collected as
// they come and checked later, against the template's questions.

import { usage } from "./errors.ts";

/** Options that take no value. */
const FLAGS = new Set(["yes", "help", "version"]);

export interface Args {
  readonly command: string | undefined;
  readonly positionals: readonly string[];
  /** Option name (without `--`) → value; a flag's value is `"true"`. */
  readonly options: ReadonlyMap<string, string>;
}

export function parseArgs(argv: readonly string[]): Args {
  const positionals: string[] = [];
  const options = new Map<string, string>();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i] ?? "";
    if (arg === "--") {
      positionals.push(...argv.slice(i + 1));
      break;
    }
    if (arg === "-h") {
      options.set("help", "true");
      continue;
    }
    if (arg === "-y") {
      options.set("yes", "true");
      continue;
    }
    if (!arg.startsWith("--")) {
      positionals.push(arg);
      continue;
    }
    const eq = arg.indexOf("=");
    const name = arg.slice(2, eq === -1 ? undefined : eq);
    if (!/^[a-z][a-z0-9-]*$/.test(name)) throw usage(`${arg} is not an option`);
    if (options.has(name)) throw usage(`--${name} is given twice`);
    if (eq !== -1) {
      if (FLAGS.has(name)) throw usage(`--${name} takes no value`);
      options.set(name, arg.slice(eq + 1));
    } else if (FLAGS.has(name)) {
      options.set(name, "true");
    } else {
      const value = argv[i + 1];
      if (value === undefined || value.startsWith("--")) throw usage(`--${name} needs a value`);
      options.set(name, value);
      i++;
    }
  }
  const [command, ...rest] = positionals;
  return { command, positionals: rest, options };
}
