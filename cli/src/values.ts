// Template values: `{{name}}` in a declaration's defaults, replacements, renames and next steps.

import { CliError } from "./errors.ts";

export type Values = ReadonlyMap<string, string>;

/** `text` with every `{{name}}` replaced; an unknown name is an error in the template. */
export function render(text: string, values: Values): string {
  return text.replace(/\{\{([A-Za-z][A-Za-z0-9]*)\}\}/g, (_, name: string) => {
    const v = values.get(name);
    if (v === undefined) throw new CliError(`the template uses {{${name}}}, which has no value`);
    return v;
  });
}

/** A project name as a slug: lower case, letters and digits, hyphens between. */
export function slug(name: string): string {
  return name
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

/** A slug as one Java / Kotlin package segment: letters and digits only, a letter first. */
export function packageSegment(name: string): string {
  const s = name.toLowerCase().replace(/[^a-z0-9]/g, "");
  return /^[a-z]/.test(s) ? s : `app${s}`;
}

/** A project name in snake case, as a Dart package name: `My-Health` → `my_health`. */
export function snake(name: string): string {
  const s = name
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
  return /^[a-z]/.test(s) ? s : `app_${s}`;
}
