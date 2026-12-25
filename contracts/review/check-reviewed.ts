// Checks the committed contracts/dist against the reviewed hashes (contracts/review/reviewed-wasm.sha256), so a WASM
// that differs from the reviewed build can't land on a branch unnoticed. deploy-contracts-v2.ts makes the same
// comparison before it uploads anything; this runs it on every change, in CI's contracts workflow.
//
//   deno run --allow-read --frozen --config backend/supabase/functions/deno.json contracts/review/check-reviewed.ts [<repo root>]
//
// It fails when the reviewed list doesn't parse (lib/reviewed-hashes.ts's rules), when a WASM the list names is
// missing from dist or differs from its reviewed hash, or when dist/SHA256SUMS doesn't match the files beside it. A
// WASM in dist that no review lists (the v1 contracts, exec-aquarius) is named but doesn't fail the check: the deploy
// script refuses to upload it.
//
// It reads the committed dist and never rebuilds. build.sh reproduces every reviewed WASM byte for byte on macOS with
// its pinned rustc and binaryen; a Linux build (CI's) doesn't yet reproduce all of them. Making the Linux build
// reproduce them is tracked separately: until then CI compares only the committed dist with the reviewed list, before
// its own build writes over dist.
import { parseReviewed, REVIEWED_FILE, sha256Hex } from "../../backend/scripts/lib/reviewed-hashes.ts";

export interface DistCheck {
  ok: boolean;
  /** One line per WASM and per check, ✓ or ✗ (or – for a WASM no review lists). */
  lines: string[];
  problems: string[];
}

async function readText(path: string): Promise<string | null> {
  try {
    return await Deno.readTextFile(path);
  } catch (e) {
    if (e instanceof Deno.errors.NotFound) return null;
    throw e;
  }
}

/** Compares `<root>contracts/dist` with `<root>contracts/review/reviewed-wasm.sha256`. `root` ends with a slash. */
export async function checkDist(root: string): Promise<DistCheck> {
  const lines: string[] = [];
  const problems: string[] = [];
  const dist = `${root}contracts/dist`;
  const hashes = new Map<string, string>();
  for await (const e of Deno.readDir(dist)) {
    if (e.isFile && e.name.endsWith(".wasm")) hashes.set(e.name, await sha256Hex(await Deno.readFile(`${dist}/${e.name}`)));
  }
  const names = [...hashes.keys()].sort();

  const reviewedText = await readText(`${root}${REVIEWED_FILE}`);
  let reviewed: Map<string, string> | null = null;
  if (reviewedText === null) problems.push(`${REVIEWED_FILE} is missing`);
  else {
    try {
      reviewed = parseReviewed(reviewedText).hashes;
    } catch (e) {
      problems.push((e as Error).message);
    }
  }
  if (reviewed) {
    for (const [name, want] of [...reviewed].sort(([a], [b]) => a.localeCompare(b))) {
      const got = hashes.get(name);
      if (got === undefined) {
        problems.push(`${name} is in the reviewed list but missing from contracts/dist`);
        lines.push(`✗ ${name}: missing from contracts/dist`);
      } else if (got !== want) {
        problems.push(`${name} differs from the reviewed build (sha256 ${got}, reviewed ${want})`);
        lines.push(`✗ ${name}: sha256 ${got}, reviewed ${want}`);
      } else {
        lines.push(`✓ ${name}: matches the reviewed hash`);
      }
    }
    for (const name of names) if (!reviewed.has(name)) lines.push(`– ${name}: in no review (deploy-contracts-v2.ts won't upload it)`);
  }

  const sumsText = await readText(`${dist}/SHA256SUMS`);
  const before = problems.length;
  if (sumsText === null) problems.push("contracts/dist/SHA256SUMS is missing");
  else {
    const listed = new Set<string>();
    for (const [i, raw] of sumsText.split(/\r?\n/).entries()) {
      const line = raw.trim();
      if (line === "") continue;
      const m = line.match(/^([0-9a-f]{64})\s+\*?(?:\S*\/)?([A-Za-z0-9_.-]+\.wasm)$/);
      if (!m) {
        problems.push(`contracts/dist/SHA256SUMS line ${i + 1}: expected "<sha256>  dist/<name>.wasm"`);
        continue;
      }
      listed.add(m[2]);
      const got = hashes.get(m[2]);
      if (got === undefined) problems.push(`contracts/dist/SHA256SUMS lists ${m[2]}, which isn't in contracts/dist`);
      else if (got !== m[1]) problems.push(`contracts/dist/SHA256SUMS has ${m[1]} for ${m[2]}, the file is ${got}`);
    }
    for (const name of names) if (!listed.has(name)) problems.push(`contracts/dist/${name} isn't in contracts/dist/SHA256SUMS`);
  }
  lines.push(problems.length === before ? "✓ contracts/dist/SHA256SUMS matches the files beside it" : "✗ contracts/dist/SHA256SUMS doesn't match the files beside it");
  return { ok: problems.length === 0, lines, problems };
}

if (import.meta.main) {
  const arg = Deno.args[0];
  const root = arg ? (arg.endsWith("/") ? arg : `${arg}/`) : new URL("../../", import.meta.url).pathname;
  const r = await checkDist(root);
  for (const l of r.lines) console.log(l);
  if (r.ok) console.log("✓ the committed contracts/dist matches the reviewed hashes");
  else {
    console.error(`✗ the committed contracts/dist doesn't match ${REVIEWED_FILE}:\n  ${r.problems.join("\n  ")}`);
    Deno.exit(1);
  }
}
