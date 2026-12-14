// What saveslot-connector shows, in the style of the Capacitor and Ionic CLIs: a question is one line
// (`? Platform › Android`, then `✔ Platform › Android` once answered), each step of the work is
// one line with its time (`✔ Copying the template in 12.40ms`), and other messages carry a tag
// (`[info]`, `[warn]`, `[error]`). On a terminal it asks with @clack/core (arrow-key choices,
// validation as you type); without one (CI, a pipe, --yes) it asks nothing and takes options and
// defaults. Colors follow the terminal: none when the output is not one, or when NO_COLOR is set.

import { performance } from "node:perf_hooks";
import { stderr, stdin, stdout } from "node:process";
import { styleText } from "node:util";
import {
  ConfirmPrompt,
  isCancel,
  MultiSelectPrompt,
  type Prompt,
  SelectPrompt,
  TextPrompt,
} from "@clack/core";
import { CliError, usage } from "./errors.ts";
import { check } from "./validate.ts";

type Style = Parameters<typeof styleText>[0];

/** `text` in `style`, on stdout or stderr when either is a color terminal. */
export function paint(style: Style, text: string, stream: NodeJS.WriteStream = stdout): string {
  return styleText(style, text, { stream });
}

const TAGS = { info: "cyan", warn: "yellow", error: "red" } as const;

/** A message with its tag, `[info] …`; errors and warnings go to stderr. */
export function tagged(kind: keyof typeof TAGS, message: string): void {
  const stream = kind === "info" ? stdout : stderr;
  stream.write(`${paint(TAGS[kind], `[${kind}]`, stream)} ${message}\n`);
}

/** Ctrl-C or Esc during a question. */
export class Cancelled extends CliError {
  constructor() {
    super("Cancelled: nothing was created.", 130);
  }
}

export interface Question {
  /** The option that answers it, e.g. `--package`. */
  readonly flag: string;
  readonly message: string;
  /** The answer given as an option, if any. */
  readonly given: string | undefined;
  readonly default: string | undefined;
  readonly validate: string | undefined;
}

export interface Choice {
  readonly value: string;
  readonly label: string;
  readonly hint?: string;
  readonly disabled?: boolean;
}

const mark = {
  ask: () => paint("cyan", "?"),
  done: () => paint("green", "✔"),
  failed: () => paint("red", "✖"),
};

/** `? message ›` while asking, `✔ message ›` once answered, `✖ message ›` when cancelled. */
function head(state: Prompt<unknown>["state"], message: string): string {
  const m = state === "submit" ? mark.done() : state === "cancel" ? mark.failed() : mark.ask();
  return `${m} ${paint("bold", message)} ${paint("dim", "›")} `;
}

/** The line under a question: its validation error, if any. */
function errorLine(prompt: { state: Prompt<unknown>["state"]; error: string }): string {
  return prompt.state === "error" ? `\n  ${paint("red", prompt.error)}` : "";
}

export class Ui {
  readonly interactive: boolean;

  /** `yes`: take every default without asking. */
  constructor(yes: boolean) {
    this.interactive = !yes && stdin.isTTY === true && stdout.isTTY === true;
  }

  /** A text answer: given as an option, asked, or the default; always validated. */
  async text(q: Question): Promise<string> {
    if (q.given !== undefined || !this.interactive) return this.unasked(q);
    const orDefault = (typed: string | undefined) =>
      typed === undefined || typed === "" ? q.default : typed;
    const prompt = new TextPrompt({
      ...(q.default === undefined ? {} : { defaultValue: q.default }),
      validate: (typed) => {
        const value = orDefault(typed);
        if (value === undefined || value.trim() === "") return "An answer is required.";
        const problem = check(q.validate, value);
        return problem === undefined ? undefined : sentence(problem);
      },
      render() {
        const top = head(this.state, q.message);
        if (this.state === "submit") return `${top}${orDefault(this.value) ?? ""}`;
        if (this.state === "cancel") return top;
        const input =
          this.userInput === "" && q.default !== undefined
            ? `${paint("inverse", q.default.charAt(0))}${paint("dim", q.default.slice(1))}`
            : this.userInputWithCursor;
        return `${top}${input}${errorLine(this)}`;
      },
    });
    return orDefault(answer(await prompt.prompt())) ?? "";
  }

  /** The answer without asking: the option's value, else the default; validated, not shown. */
  unasked(q: Question): string {
    if (q.given !== undefined) {
      const problem = check(q.validate, q.given);
      if (problem !== undefined) throw usage(`${q.flag} ${q.given} ${problem}: ${q.message}`);
      return q.given;
    }
    if (q.default === undefined) throw usage(`${q.flag} is required: ${q.message}`);
    const problem = check(q.validate, q.default);
    if (problem !== undefined) {
      throw usage(`${q.flag}: the default ${q.default} ${problem}: ${q.message}`);
    }
    return q.default;
  }

  /** Yes or no; without a terminal, `fallback`. `details`, under the question, say what it is about. */
  async confirm(message: string, fallback: boolean, details = ""): Promise<boolean> {
    const under = details === "" ? "" : `\n${details}`;
    if (!this.interactive) {
      if (details !== "") tagged("info", `Using the defaults:\n${details}`);
      return fallback;
    }
    const prompt = new ConfirmPrompt({
      active: "Yes",
      inactive: "No",
      initialValue: fallback,
      render() {
        const top = head(this.state, message);
        // Customizing asks each of the details next, so they are not left on screen.
        if (this.state === "submit") return `${top}${this.value === true ? "Yes" : `No${under}`}`;
        if (this.state === "cancel") return top;
        const option = (label: string, on: boolean) =>
          on ? paint(["cyan", "underline"], label) : paint("dim", label);
        return `${top}${option("No", this.value !== true)} ${paint("dim", "/")} ${option("Yes", this.value === true)}${under}`;
      },
    });
    return answer(await prompt.prompt()) === true;
  }

  /**
   * Some of `choices`: given as an option (`a,b,c`), or chosen with the arrow keys and space;
   * `defaults` without a terminal. At least one.
   */
  async multiselect(
    q: { flag: string; message: string; given: string | undefined },
    choices: readonly Choice[],
    defaults: readonly string[],
  ): Promise<string[]> {
    if (q.given !== undefined) {
      const picked = [
        ...new Set(
          q.given
            .split(",")
            .map((s) => s.trim())
            .filter((s) => s !== ""),
        ),
      ];
      const unknown = picked.filter((v) => !choices.some((c) => c.value === v));
      if (picked.length === 0 || unknown.length > 0) {
        throw usage(
          `${q.flag} takes some of ${choices.map((c) => c.value).join(", ")}, comma-separated`,
        );
      }
      return picked;
    }
    if (!this.interactive) return [...defaults];
    const prompt = new MultiSelectPrompt<Choice>({
      options: [...choices],
      initialValues: [...defaults],
      required: true,
      validate: (value) =>
        value === undefined || value.length === 0 ? "Choose at least one." : undefined,
      render() {
        const top = head(this.state, q.message);
        const chosen = this.value ?? [];
        if (this.state === "submit") return `${top}${labels(choices, chosen)}`;
        if (this.state === "cancel") return top;
        const rows = this.options.map((c, i) => {
          const on = chosen.includes(c.value);
          const box = on ? paint("green", "◉") : paint("dim", "◯");
          const label = i === this.cursor ? paint(["cyan", "underline"], c.label) : c.label;
          return `${i === this.cursor ? paint("cyan", "❯") : " "} ${box} ${label}`;
        });
        return `${top}${paint("dim", "space to choose, enter to confirm")}\n${rows.join("\n")}${errorLine(this)}`;
      },
    });
    return answer(await prompt.prompt()) ?? [...defaults];
  }

  /** One of `choices`: given as an option, or chosen with the arrow keys. */
  async select(
    q: { flag: string; message: string; given: string | undefined },
    choices: readonly Choice[],
  ): Promise<string> {
    const usable = choices.filter((c) => c.disabled !== true);
    if (q.given !== undefined || !this.interactive) {
      const value = q.given;
      if (value === undefined) {
        throw usage(`${q.flag} is required: one of ${usable.map((c) => c.value).join(", ")}`);
      }
      const choice = choices.find((c) => c.value === value);
      if (choice === undefined)
        throw usage(`${q.flag} must be one of ${choices.map((c) => c.value).join(", ")}`);
      return choice.value;
    }
    const prompt = new SelectPrompt<Choice>({
      options: [...choices],
      ...(usable[0] === undefined ? {} : { initialValue: usable[0].value }),
      render() {
        const top = head(this.state, q.message);
        if (this.state === "submit") return `${top}${labels(choices, [this.value ?? ""])}`;
        if (this.state === "cancel") return top;
        const rows = this.options.map((c, i) => {
          if (c.disabled === true) {
            return `    ${paint(["dim", "strikethrough"], c.label)}  ${paint("dim", c.hint ?? "")}`;
          }
          const hint = c.hint === undefined ? "" : `  ${paint("dim", c.hint)}`;
          return i === this.cursor
            ? `${paint("cyan", "❯")}   ${paint(["cyan", "underline"], c.label)}${hint}`
            : `    ${c.label}`;
        });
        return `${top}${paint("dim", "arrow keys to move, enter to choose")}\n${rows.join("\n")}`;
      },
    });
    const value = answer(await prompt.prompt());
    if (value === undefined) throw new Cancelled();
    return value;
  }

  /** Lines under a question, dimmed: what is taken as it is unless the user customizes it. */
  defaults(rows: readonly [string, string][], packed: readonly [string, string][]): string {
    const width = Math.max(0, ...rows.map(([k]) => k.length)) + 2;
    const lines = rows.map(([k, v]) => `  ${paint("dim", k.padEnd(width))}${v}`);
    const columns = Math.max(40, stdout.columns ?? 80);
    let line = "";
    for (const [k, v] of packed) {
      const item = `${k} ${v}`;
      if (line !== "" && 2 + line.length + 3 + item.length > columns) {
        lines.push(`  ${paint("dim", line)}`);
        line = "";
      }
      line = line === "" ? item : `${line} · ${item}`;
    }
    if (line !== "") lines.push(`  ${paint("dim", line)}`);
    return lines.join("\n");
  }

  /**
   * One step of the work: `… message` while it runs (on a terminal), then
   * `✔ message in 12.40ms`, or `✖ message` when it throws.
   */
  step<T>(message: string, work: () => T): T {
    const live = stdout.isTTY === true;
    if (live) stdout.write(`${paint("dim", "…")} ${message}`);
    const clear = live ? "\r\u001b[2K" : "";
    const started = performance.now();
    try {
      const result = work();
      const took = paint("dim", `in ${duration(performance.now() - started)}`);
      stdout.write(`${clear}${mark.done()} ${message} ${took}\n`);
      return result;
    } catch (e) {
      stdout.write(`${clear}${mark.failed()} ${message}\n`);
      throw e;
    }
  }

  info(message: string): void {
    tagged("info", message);
  }

  warn(message: string): void {
    tagged("warn", message);
  }

  /** A titled list, such as the next steps. */
  list(title: string, lines: readonly string[]): void {
    stdout.write(`\n${paint("bold", title)}\n${lines.map((l) => `  ${l}`).join("\n")}\n\n`);
  }
}

/** A prompt's answer, or Cancelled when the user pressed Ctrl-C or Esc. */
function answer<T>(value: T | undefined): Exclude<T, symbol> | undefined {
  if (isCancel(value)) throw new Cancelled();
  return value as Exclude<T, symbol> | undefined;
}

/** The labels of `values` among `choices`, comma-separated. */
function labels(choices: readonly Choice[], values: readonly string[]): string {
  return values.map((v) => choices.find((c) => c.value === v)?.label ?? v).join(", ");
}

/** `12.40ms` below a second, `2.41s` above. */
function duration(ms: number): string {
  return ms < 1000 ? `${ms.toFixed(2)}ms` : `${(ms / 1000).toFixed(2)}s`;
}

/** A validation problem as a sentence: capital first letter, full stop. */
function sentence(problem: string): string {
  const s = problem.charAt(0).toUpperCase() + problem.slice(1);
  return /[.!?]$/.test(s) ? s : `${s}.`;
}
