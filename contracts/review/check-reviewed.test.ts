// Tests for check-reviewed.ts: the committed dist passes, and a copy of it fails for a changed WASM, a reviewed WASM
// that is missing, a stale SHA256SUMS and a reviewed list that doesn't parse or isn't there.
//
//   deno test --allow-read --allow-write --frozen --config backend/supabase/functions/deno.json contracts/review/
import { assert, assertEquals, assertFalse, assertStringIncludes } from "jsr:@std/assert@1";
import { checkDist } from "./check-reviewed.ts";

const repo = new URL("../../", import.meta.url).pathname;

/** A temporary root with copies of contracts/dist and the reviewed list. */
async function copy(): Promise<string> {
  const root = `${await Deno.makeTempDir()}/`;
  await Deno.mkdir(`${root}contracts/dist`, { recursive: true });
  await Deno.mkdir(`${root}contracts/review`, { recursive: true });
  for await (const e of Deno.readDir(`${repo}contracts/dist`)) {
    if (e.isFile) await Deno.copyFile(`${repo}contracts/dist/${e.name}`, `${root}contracts/dist/${e.name}`);
  }
  await Deno.copyFile(`${repo}contracts/review/reviewed-wasm.sha256`, `${root}contracts/review/reviewed-wasm.sha256`);
  return root;
}

async function withCopy(fn: (root: string) => Promise<void>) {
  const root = await copy();
  try {
    await fn(root);
  } finally {
    await Deno.remove(root, { recursive: true });
  }
}

Deno.test("the committed contracts/dist matches the reviewed hashes", async () => {
  const r = await checkDist(repo);
  assertEquals(r.problems, []);
  assert(r.ok);
  assert(r.lines.includes("✓ dyor_launchpad_v2.wasm: matches the reviewed hash"), r.lines.join("\n"));
  assert(r.lines.includes("✓ contracts/dist/SHA256SUMS matches the files beside it"), r.lines.join("\n"));
});

Deno.test("a reviewed WASM changed by one byte fails, naming it", async () => {
  await withCopy(async (root) => {
    const f = `${root}contracts/dist/dyor_moments_v2.wasm`;
    const bytes = await Deno.readFile(f);
    bytes[bytes.length - 1] ^= 1;
    await Deno.writeFile(f, bytes);
    const r = await checkDist(root);
    assertFalse(r.ok);
    assertStringIncludes(r.problems.join("\n"), "dyor_moments_v2.wasm differs from the reviewed build");
    // SHA256SUMS no longer matches the file either.
    assertStringIncludes(r.problems.join("\n"), "contracts/dist/SHA256SUMS has");
  });
});

Deno.test("a changed WASM with SHA256SUMS rewritten to match still fails against the reviewed list", async () => {
  await withCopy(async (root) => {
    const f = `${root}contracts/dist/dyor_launch_token_v2.wasm`;
    const bytes = await Deno.readFile(f);
    bytes[0] ^= 1;
    await Deno.writeFile(f, bytes);
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    const hex = [...digest].map((b) => b.toString(16).padStart(2, "0")).join("");
    const sums = `${root}contracts/dist/SHA256SUMS`;
    const text = (await Deno.readTextFile(sums)).replace(/^[0-9a-f]{64}(\s+dist\/dyor_launch_token_v2\.wasm)$/m, `${hex}$1`);
    await Deno.writeTextFile(sums, text);
    const r = await checkDist(root);
    assertFalse(r.ok);
    assertEquals(r.problems.length, 1, r.problems.join("\n"));
    assertStringIncludes(r.problems[0], "dyor_launch_token_v2.wasm differs from the reviewed build");
  });
});

Deno.test("a reviewed WASM missing from dist fails", async () => {
  await withCopy(async (root) => {
    await Deno.remove(`${root}contracts/dist/dyor_disperse.wasm`);
    const r = await checkDist(root);
    assertFalse(r.ok);
    assertStringIncludes(r.problems.join("\n"), "dyor_disperse.wasm is in the reviewed list but missing from contracts/dist");
  });
});

Deno.test("a WASM in no review is named but doesn't fail; a missing or broken reviewed list fails", async () => {
  await withCopy(async (root) => {
    const ok = await checkDist(root);
    assert(ok.lines.some((l) => l.startsWith("– dyor_launchpad.wasm: in no review")), ok.lines.join("\n"));
    assert(ok.ok);
    const list = `${root}contracts/review/reviewed-wasm.sha256`;
    await Deno.writeTextFile(list, `${await Deno.readTextFile(list)}${"0".repeat(64)}  dist/dyor_extra.wasm\n`);
    const after = await checkDist(root);
    assertFalse(after.ok);
    assertStringIncludes(after.problems.join("\n"), "dyor_extra.wasm comes after the last commit line");
    await Deno.remove(list);
    const gone = await checkDist(root);
    assertFalse(gone.ok);
    assertStringIncludes(gone.problems.join("\n"), "contracts/review/reviewed-wasm.sha256 is missing");
  });
});
