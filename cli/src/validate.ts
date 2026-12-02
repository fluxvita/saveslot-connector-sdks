// Validation rules for answers: built-in rules by name, or a regular expression.

const KEYWORDS = new Set(
  // Java
  (
    "abstract assert boolean break byte case catch char class const continue default do double " +
    "else enum extends final finally float for goto if implements import instanceof int interface " +
    "long native new package private protected public return short static strictfp super switch " +
    "synchronized this throw throws transient try void volatile while true false null _ " +
    // Kotlin (hard keywords)
    "as fun in is object typealias typeof val var when"
  ).split(" "),
);

const SWIFT_KEYWORDS = new Set(
  (
    "associatedtype class deinit enum extension fileprivate func import init inout internal let " +
    "open operator private protocol public rethrows static struct subscript typealias var break " +
    "case continue default defer do else fallthrough for guard if in repeat return switch where " +
    "while as Any catch false is nil super self Self throw throws true try"
  ).split(" "),
);

const DART_KEYWORDS = new Set(
  (
    "abstract as assert async await base break case catch class const continue covariant default " +
    "deferred do dynamic else enum export extends extension external factory false final finally " +
    "for function get hide if implements import in interface is late library mixin new null of on " +
    "operator part required rethrow return sealed set show static super switch sync this throw " +
    "true try type typedef var void when while with yield"
  ).split(" "),
);

/**
 * Characters that need escaping somewhere a name is written (XML and plists, HTML, JSON, C and
 * Dart strings, Gradle): refused, so a name goes into every file as it is.
 */
const UNSAFE = /[<>&"'\\$`]/;

/** Built-in rules: undefined when the value passes, else why not. */
const RULES: Record<string, (v: string) => string | undefined> = {
  /**
   * An application ID both Android and Apple take (Flutter uses one for both): segments of
   * letters and digits, a letter first, no underscores or hyphens; at least two.
   */
  appId: (v) => {
    const parts = v.split(".");
    if (parts.length < 2) return "needs at least two segments, e.g. com.acme.health";
    for (const p of parts) {
      if (!/^[A-Za-z][A-Za-z0-9]*$/.test(p)) {
        return `segment "${p}" must start with a letter and hold letters and digits only (Apple refuses _ and Android -)`;
      }
      if (KEYWORDS.has(p)) return `segment "${p}" is a Java or Kotlin keyword`;
    }
    return undefined;
  },
  /** A Dart package name: lower case, digits and underscores, a letter first. */
  dartName: (v) => {
    if (!/^[a-z][a-z0-9_]*$/.test(v))
      return "must be lower case letters, digits and underscores, a letter first";
    return DART_KEYWORDS.has(v) ? `"${v}" is a Dart keyword` : undefined;
  },
  /** A name users see: not empty, at most 50 characters, none that needs escaping. */
  displayName: (v) => {
    if (v.trim() === "" || [...v].length > 50) return "must not be empty, at most 50 characters";
    if (UNSAFE.test(v)) return "must not hold < > & \" ' \\ $ or `";
    // Android reads a string resource starting with @ or ? as a reference to another resource.
    return /^[@?]/.test(v) ? "must not start with @ or ?" : undefined;
  },
  /** Text that is not empty and holds no character that needs escaping. */
  plainText: (v) => {
    if (v.trim() === "") return "must not be empty";
    return UNSAFE.test(v) ? "must not hold < > & \" ' \\ $ or `" : undefined;
  },
  /** A Java / Kotlin package name: `com.acme.health`. */
  javaPackage: (v) => {
    const parts = v.split(".");
    if (parts.length < 2) return "needs at least two segments, e.g. com.acme.health";
    for (const p of parts) {
      if (!/^[A-Za-z][A-Za-z0-9_]*$/.test(p)) {
        return `segment "${p}" must start with a letter and hold letters, digits and underscores only`;
      }
      if (KEYWORDS.has(p)) return `segment "${p}" is a Java or Kotlin keyword`;
    }
    return undefined;
  },
  /** An Apple bundle identifier: `com.acme.health`. */
  bundleId: (v) =>
    /^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(v)
      ? undefined
      : "needs at least two segments of letters, digits and hyphens, e.g. com.acme.health",
  /** A Swift identifier. */
  swiftIdentifier: (v) => {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(v)) {
      return "must start with a letter or underscore and hold letters, digits and underscores only";
    }
    return SWIFT_KEYWORDS.has(v) ? `"${v}" is a Swift keyword` : undefined;
  },
  /** An npm package name. */
  npmName: (v) =>
    v.length <= 214 && /^(@[a-z0-9-~][a-z0-9-._~]*\/)?[a-z0-9-~][a-z0-9-._~]*$/.test(v)
      ? undefined
      : "must be a valid npm package name: lower case, digits, - . _ ~",
  /** A project name: a letter first, then letters, digits and hyphens, at most 50. */
  projectName: (v) =>
    /^[A-Za-z][A-Za-z0-9-]{0,49}$/.test(v)
      ? undefined
      : "must start with a letter and hold letters, digits and hyphens only, at most 50",
  /** A connector ID, in reverse-domain form: `com.acme.health`. */
  connectorId: (v) =>
    /^[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+$/i.test(v)
      ? undefined
      : "must be in reverse-domain form, e.g. com.acme.health",
  /** Text that is not empty, at most 50 characters. */
  shortText: (v) =>
    v.trim() !== "" && [...v].length <= 50 ? undefined : "must not be empty, at most 50 characters",
  /** Text that is not empty. */
  text: (v) => (v.trim() !== "" ? undefined : "must not be empty"),
};

/** Whether `rule` names a built-in rule. */
export function isRule(rule: string): boolean {
  return Object.hasOwn(RULES, rule);
}

/** Undefined when `value` passes `rule` (a built-in rule's name, or a regular expression). */
export function check(rule: string | undefined, value: string): string | undefined {
  if (rule === undefined) return undefined;
  const builtIn = RULES[rule];
  if (builtIn !== undefined) return builtIn(value);
  return new RegExp(rule).test(value) ? undefined : "is not accepted";
}
