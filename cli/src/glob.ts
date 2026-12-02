// Globs over relative paths with `/` separators: `**` any number of directories, `*` any run of
// characters within one name, `?` one character. A pattern ending in `/` or naming a directory
// matches everything under it.

/** A matcher for one glob. */
export function globMatcher(glob: string): (path: string) => boolean {
  let source = "";
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i] ?? "";
    if (c === "*" && glob[i + 1] === "*") {
      // `**/` is zero or more directories; a trailing `**` is anything.
      if (glob[i + 2] === "/") {
        source += "(?:.*/)?";
        i += 2;
      } else {
        source += ".*";
        i += 1;
      }
    } else if (c === "*") {
      source += "[^/]*";
    } else if (c === "?") {
      source += "[^/]";
    } else {
      source += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
    }
  }
  const exact = new RegExp(`^${source}$`);
  const under = new RegExp(`^${source.replace(/\/$/, "")}/`);
  return (path) => exact.test(path) || under.test(path);
}

/** Whether `path` matches any of `globs`. */
export function matchesAny(globs: readonly string[], path: string): boolean {
  return globs.some((g) => globMatcher(g)(path));
}
