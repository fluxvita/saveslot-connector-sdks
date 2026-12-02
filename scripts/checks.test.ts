// Tests for the repository check scripts: each check must fail on the inputs it exists to catch.

import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { dcoProblem } from "./check-dco.ts";
import {
  decodeTerms,
  formatHit,
  scan,
  termMatcher,
  trackedFiles,
} from "./check-forbidden-terms.ts";
import { titleProblem } from "./check-mr-title.ts";
import { ciEnv } from "./ci-env.ts";

const REPO = resolve(import.meta.dirname, "..");
const dirs: string[] = [];

afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

describe("DCO", () => {
  const commit = (message: string) => ({
    sha: "0",
    authorName: "A",
    authorEmail: "a@example.com",
    message,
  });

  it("requires a sign-off by the author", () => {
    expect(dcoProblem(commit("feat: x\n\nSigned-off-by: A <a@example.com>\n"))).toBeUndefined();
    expect(dcoProblem(commit("feat: x\n"))).toBe("missing Signed-off-by");
    expect(dcoProblem(commit("feat: x\n\nSigned-off-by: B <b@example.com>\n"))).toMatch(
      /from the author/,
    );
  });
});

describe("pull request title", () => {
  it("accepts Conventional Commits, with or without a scope or a breaking-change mark", () => {
    for (const t of [
      "feat(android): translate the write path",
      "fix: trace the writer itself",
      "docs(spec)!: rename a block",
      "Draft: test(fixtures): cover init",
      "chore(release): saveslot-connector-android 1.3.0",
    ]) {
      expect(titleProblem(t), t).toBeUndefined();
    }
  });

  it("rejects other titles", () => {
    for (const t of [
      "Add the write path",
      "feature: x",
      "Feat: x",
      "feat(Android): x",
      "feat(): x",
      "feat:x",
      "feat: ",
      "feat(cli) x",
      " feat: x",
      "",
    ]) {
      expect(titleProblem(t), JSON.stringify(t)).toBeDefined();
    }
  });
});

describe("forbidden terms", () => {
  // A made-up list; the real one is never part of the repository.
  const FAKE = ["Zorblax", "Quux Widget", "紫色河马"];
  const b64 = (terms: string[]) => Buffer.from(terms.join("\n")).toString("base64");

  function repo(files: Record<string, string | Buffer>): string {
    const root = mkdtempSync(join(tmpdir(), "saveslot-terms-"));
    dirs.push(root);
    for (const [path, body] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), body);
    }
    const git = (...args: string[]) => execFileSync("git", args, { cwd: root, stdio: "pipe" });
    git("init", "-q");
    git("add", "-A");
    return root;
  }

  it("decodes newline-separated terms, ignoring blank lines and spaces", () => {
    expect(decodeTerms(Buffer.from(" a \r\n\nb c\n").toString("base64"))).toEqual(["a", "b c"]);
  });

  it("matches case-insensitively at word boundaries, and CJK terms inside CJK text", () => {
    const m = termMatcher("Zorblax");
    expect(m.test("see ZORBLAX here")).toBe(true);
    expect(m.test("zorblax.")).toBe(true);
    expect(m.test("Zorblaxes")).toBe(false);
    expect(m.test("myZorblax")).toBe(false);
    expect(termMatcher("Quux Widget").test("a quux  widget b")).toBe(true);
    expect(termMatcher("紫色河马").test("这是紫色河马的说明")).toBe(true);
    expect(termMatcher("a.b").test("axb")).toBe(false);
  });

  it("reports terms in contents, file names, commit messages and the title, by index", () => {
    const root = repo({
      "docs/a.md": "line one\nmentions zorblax here\n",
      "zorblax-notes.txt": "clean\n",
      "cli/src/b.ts": "// 紫色河马\nconst quux = 1;\n",
      "img.bin": Buffer.from([0, 1, 2, 0x5a, 0x6f, 0x72, 0x62, 0x6c, 0x61, 0x78]),
    });
    const hits = scan({
      root,
      files: trackedFiles(root),
      terms: FAKE,
      commits: [{ sha: "abcdef0123456789", message: "feat: x\n\nabout Quux Widget\n" }],
      title: "fix: zorblax",
    }).map(formatHit);
    expect(hits.sort()).toEqual(
      [
        "docs/a.md:2: forbidden term #1",
        "zorblax-notes.txt (file name): forbidden term #1",
        "cli/src/b.ts:1: forbidden term #3",
        "commit abcdef012345:3: forbidden term #2",
        "MR title: forbidden term #1",
      ].sort(),
    );
  });

  it("reports ruling-number references in the packages and the spec, not elsewhere", () => {
    const root = repo({
      "android/sdk/src/main/kotlin/X.kt": "// see R204\n",
      "docs/zh-CN/spec/a.md": "按 R112 处理\n",
      "docs/zh-CN/process/b.md": "R204 is fine here\n",
      // Two digits, a leading zero, or inside a word: not a ruling number.
      "cli/src/y.ts": "const R20 = 1; // XR204 R042\n",
      // Any number from R100 up: R461 and R1000 as much as R204.
      "react-native/src/z.test.ts": 'it("a fate (R461 ①)", () => {});\n',
      "ios/Sources/W.swift": "// R300\n",
      "docs/zh-CN/guide/c.md": "见 R1000\n",
    });
    const hits = scan({ root, files: trackedFiles(root), terms: [] }).map(formatHit);
    const ruling = "ruling-number reference (cite the spec section instead)";
    expect(hits.sort()).toEqual(
      [
        `android/sdk/src/main/kotlin/X.kt:1: ${ruling}`,
        `docs/zh-CN/guide/c.md:1: ${ruling}`,
        `docs/zh-CN/spec/a.md:1: ${ruling}`,
        `ios/Sources/W.swift:1: ${ruling}`,
        `react-native/src/z.test.ts:1: ${ruling}`,
      ].sort(),
    );
  });

  const SCRIPT = join(REPO, "scripts/check-forbidden-terms.ts");
  function run(root: string, env: Record<string, string>) {
    const clean = Object.fromEntries(
      Object.entries(process.env).filter(
        ([k]) =>
          !k.startsWith("CI_") &&
          !k.startsWith("SAVESLOT_CI_") &&
          k !== "SAVESLOT_FORBIDDEN_TERMS_B64",
      ),
    );
    const r = spawnSync("node", ["--no-warnings", SCRIPT], {
      cwd: root,
      env: { ...clean, ...env },
      encoding: "utf8",
    });
    return { code: r.status, output: `${r.stdout}${r.stderr}` };
  }

  it("fails on a hit and never prints a term or the encoded list", () => {
    const root = repo({ "a.md": "one Quux Widget, one 紫色河马\n" });
    const encoded = b64(FAKE);
    const r = run(root, { SAVESLOT_FORBIDDEN_TERMS_B64: encoded });
    expect(r.code).toBe(1);
    expect(r.output).toContain("a.md:1: forbidden term #2");
    expect(r.output).toContain("a.md:1: forbidden term #3");
    for (const secret of [...FAKE, encoded, ...FAKE.map((t) => t.toLowerCase())]) {
      expect(r.output).not.toContain(secret);
    }
    expect(r.output.toLowerCase()).not.toMatch(/zorblax|quux|widget|河马/);
  });

  it("passes a clean tree", () => {
    const root = repo({ "a.md": "nothing to see\n" });
    const r = run(root, { SAVESLOT_FORBIDDEN_TERMS_B64: b64(FAKE) });
    expect(r.code).toBe(0);
    expect(r.output).toContain("Forbidden terms OK: 3 term(s)");
  });

  it("without the list: fails where the workflow says it is required, warns elsewhere (a fork)", () => {
    const root = repo({ "a.md": "nothing to see\n" });
    expect(run(root, { SAVESLOT_CI_TERMS_REQUIRED: "true" }).code).toBe(1);
    const fork = run(root, { SAVESLOT_CI_TERMS_REQUIRED: "false" });
    expect(fork.code).toBe(0);
    expect(fork.output).toMatch(/Warning: SAVESLOT_FORBIDDEN_TERMS_B64 is not set/);
  });
});

describe("the CI run's variables", () => {
  it("the base, the title, and whether the list is required", () => {
    expect(
      ciEnv({
        SAVESLOT_CI_BASE: "def",
        SAVESLOT_CI_TITLE: "docs: y",
        SAVESLOT_CI_TERMS_REQUIRED: "false",
      }),
    ).toEqual({ base: "def", title: "docs: y", termsRequired: false });
    expect(ciEnv({ SAVESLOT_CI_TERMS_REQUIRED: "true" }).termsRequired).toBe(true);
    expect(ciEnv({})).toEqual({ base: undefined, title: undefined, termsRequired: false });
  });

  it("an empty base is none; an empty title is still a title, to be refused", () => {
    expect(ciEnv({ SAVESLOT_CI_BASE: "", SAVESLOT_CI_TITLE: "" })).toEqual({
      base: undefined,
      title: "",
      termsRequired: false,
    });
  });
});
