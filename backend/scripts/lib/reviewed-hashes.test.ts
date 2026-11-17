// The reviewed-WASM gate (decision L16, finding F13): the same check for testnet and testnet-qa.
import { assert, assertEquals, assertStringIncludes, assertThrows } from "jsr:@std/assert@1";
import { checkReviewed, describeReviewed, parseReviewed, requireReviewed, sha256Hex } from "./reviewed-hashes.ts";

const wasmA = new TextEncoder().encode("\0asm launchpad-v2 build");
const wasmB = new TextEncoder().encode("\0asm lp-locker build");

async function reviewedFor(files: [string, Uint8Array][], commit = "e324f0c"): Promise<string> {
  const lines = await Promise.all(files.map(async ([f, b]) => `${await sha256Hex(b)}  dist/${f}`));
  return `${lines.join("\n")}\ncommit ${commit}\n`;
}

for (const deployment of ["testnet", "testnet-qa"]) {
  Deno.test(`${deployment}: a missing reviewed file is refused, and the dry run says a real deploy stops there`, async () => {
    const c = checkReviewed(deployment, null, [{ file: "dyor_launchpad_v2.wasm", sha256: await sha256Hex(wasmA) }]);
    assert(!c.ok);
    assert(c.missingFile);
    assertThrows(() => requireReviewed(c), Error, "nothing was deployed");
    assertStringIncludes(describeReviewed(c)[0], "missing: a real deploy stops here");
  });

  Deno.test(`${deployment}: a WASM that differs from the reviewed build by one byte is refused`, async () => {
    const reviewed = await reviewedFor([["dyor_launchpad_v2.wasm", wasmA], ["dyor_lp_locker.wasm", wasmB]]);
    const changed = Uint8Array.from(wasmA);
    changed[changed.length - 1] ^= 1;
    const c = checkReviewed(deployment, reviewed, [
      { file: "dyor_launchpad_v2.wasm", sha256: await sha256Hex(changed) },
      { file: "dyor_lp_locker.wasm", sha256: await sha256Hex(wasmB) },
    ]);
    assert(!c.ok);
    assertEquals(c.rows.map((r) => r.status), ["mismatch", "match"]);
    assertStringIncludes(c.problems[0], "dyor_launchpad_v2.wasm differs from the reviewed build");
    assertThrows(() => requireReviewed(c));
  });

  Deno.test(`${deployment}: a WASM absent from the reviewed list is refused`, async () => {
    const reviewed = await reviewedFor([["dyor_launchpad_v2.wasm", wasmA]]);
    const c = checkReviewed(deployment, reviewed, [
      { file: "dyor_launchpad_v2.wasm", sha256: await sha256Hex(wasmA) },
      { file: "dyor_lp_locker.wasm", sha256: await sha256Hex(wasmB) },
    ]);
    assert(!c.ok);
    assertEquals(c.rows[1].status, "not-reviewed");
    assertThrows(() => requireReviewed(c), Error, "dyor_lp_locker.wasm is not in the reviewed list");
  });

  Deno.test(`${deployment}: an exact match is accepted`, async () => {
    const reviewed = await reviewedFor([["dyor_launchpad_v2.wasm", wasmA], ["dyor_lp_locker.wasm", wasmB]]);
    const c = checkReviewed(deployment, reviewed, [
      { file: "dyor_launchpad_v2.wasm", sha256: await sha256Hex(wasmA) },
      { file: "dyor_lp_locker.wasm", sha256: await sha256Hex(wasmB) },
    ]);
    assert(c.ok, c.problems.join("\n"));
    assertEquals(c.commit, "e324f0c");
    requireReviewed(c);
    assertStringIncludes(describeReviewed(c).at(-1)!, "every WASM matches the reviewed list");
  });

  Deno.test(`${deployment}: a WASM absent from dist is refused even when the list has it`, async () => {
    const reviewed = await reviewedFor([["dyor_launchpad_v2.wasm", wasmA]]);
    const c = checkReviewed(deployment, reviewed, [{ file: "dyor_launchpad_v2.wasm", sha256: null }]);
    assert(!c.ok);
    assertEquals(c.rows[0].status, "absent");
  });
}

Deno.test("the reviewed file takes SHA256SUMS lines with or without a directory, comments and a commit line", () => {
  const h = "ab".repeat(32);
  const r = parseReviewed(`# reviewed by CT-19\n${h}  dist/dyor_a.wasm\n${h.toUpperCase()} *dyor_b.wasm\n\n# commit: 0123abc\n`);
  assertEquals([...r.hashes.entries()], [["dyor_a.wasm", h], ["dyor_b.wasm", h]]);
  assertEquals(r.commit, "0123abc");
  assertThrows(() => parseReviewed(`${h}  dist/dyor_a.wasm\nsomething else\n`), Error, "line 2");
  assertThrows(() => parseReviewed(`${h}  dist/dyor_a.wasm\n${"cd".repeat(32)}  dist/dyor_a.wasm\n`), Error, "listed twice");
  // A malformed reviewed file is a refusal too, not a crash.
  const c = checkReviewed("testnet", "garbage", [{ file: "dyor_a.wasm", sha256: h }]);
  assert(!c.ok);
  assertStringIncludes(c.problems[0], "line 1");
});

Deno.test("each block of the reviewed file names the commit its WASMs were built from", async () => {
  const v2 = await sha256Hex(wasmA);
  const disperse = await sha256Hex(wasmB);
  const later = "cd".repeat(32);
  const aba = "aba398da082973ff2898a0f49c697a4a4f22149c";
  const df = "df361e46059a6268f6b2797dcd150f8f3e5df410";
  // CT-19's list and its commit line, then Disperse's own block, as the owner's approval appends it.
  const text = `${v2}  dist/dyor_launchpad_v2.wasm\ncommit ${aba}\n# dyor_disperse.wasm: contracts/disperse\n${disperse}  dist/dyor_disperse.wasm\ncommit ${df}\n`;
  const r = parseReviewed(text);
  assertEquals(r.commits.get("dyor_launchpad_v2.wasm"), aba);
  assertEquals(r.commits.get("dyor_disperse.wasm"), df);
  const alone = checkReviewed("testnet", text, [{ file: "dyor_disperse.wasm", sha256: disperse }]);
  assert(alone.ok);
  assertEquals(alone.commit, df);
  assertStringIncludes(describeReviewed(alone)[0], `(built from ${df})`);
  assertEquals(alone.rows[0].commit, df);
  assertEquals(checkReviewed("testnet", text, [{ file: "dyor_launchpad_v2.wasm", sha256: v2 }]).commit, aba);
  assertEquals(checkReviewed("testnet", text, [{ file: "dyor_launchpad_v2.wasm", sha256: v2 }, { file: "dyor_disperse.wasm", sha256: disperse }]).commit,
    `${aba}, ${df}`);
  // With several blocks, a WASM after the last commit line names none.
  const trailing = parseReviewed(`${text}${later}  dist/dyor_later.wasm\n`);
  assertEquals(trailing.commits.get("dyor_later.wasm"), null);
  assertEquals(checkReviewed("testnet", `${text}${later}  dist/dyor_later.wasm\n`, [{ file: "dyor_later.wasm", sha256: later }]).commit, null);
  // One commit line names every WASM, wherever it is.
  const top = parseReviewed(`# commit: 0123abc\n${v2}  dist/dyor_launchpad_v2.wasm\n`);
  assertEquals(top.commits.get("dyor_launchpad_v2.wasm"), "0123abc");
});
