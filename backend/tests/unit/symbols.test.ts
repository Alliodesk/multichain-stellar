// Tickers that imitate another (docs/DESIGN-stellar-parity.md §6.9, §6.11, §12.5): the look-alike fold (0→O, 1/L→I,
// 5→S, 8→B, after accents and Cyrillic and Greek capitals drawn like Latin ones are taken as those); the reserved list
// is the network's own plus every registry code; create and metadata refuse a reserved-looking ticker with 400
// look_alike_symbol, an invalid one with 400 bad_symbol, and with 400 bad_name a name over 32 UTF-8 bytes (counted once
// it is composed, NFC) or one holding a control or invisible formatting character (an emoji's joiners aside).
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import { setTestEnv } from "../fixtures/routes/harness.ts";

setTestEnv();
const { foldSymbol, imitatedSymbol, imitates, reservedSymbols, symbolLooksReserved } = await import("../../supabase/functions/_shared/symbols.ts");
const { launchName, launchSymbol } = await import("../../supabase/functions/_shared/launch_metadata.ts");
const { MAINNET, TESTNET } = await import("../../supabase/functions/_shared/networks.ts");
const { ApiError } = await import("../../supabase/functions/_shared/http.ts");

/** The status and code `fn` is refused with; throws when it isn't refused. */
const code = (fn: () => unknown) => {
  try {
    fn();
  } catch (err) {
    assert(err instanceof ApiError);
    return [err.status, err.code];
  }
  throw new Error("not refused");
};

Deno.test("the fold: 0→O, 1→I, L→I, 5→S, 8→B, in upper case", () => {
  assertEquals(foldSymbol("usdc"), "USDC");
  assertEquals(foldSymbol("U5DC"), "USDC");
  assertEquals(foldSymbol("XLM"), "XIM");
  assertEquals(foldSymbol("X1M"), "XIM");
  assertEquals(foldSymbol("M0N"), "MON");
  assertEquals(foldSymbol("8TC"), "BTC");
  assertEquals(foldSymbol("ECAT"), "ECAT");
});

Deno.test("the fold sees through accents, full-width letters and Cyrillic or Greek capitals drawn like Latin ones", () => {
  assertEquals(foldSymbol("USDĆ"), "USDC");
  assertEquals(foldSymbol("ＵＳＤＣ"), "USDC");
  // Cyrillic С (U+0421) and Greek Χ (U+03A7).
  assertEquals(foldSymbol("USD\u0421"), "USDC");
  assertEquals(foldSymbol("\u03A7LM"), "XIM");
});

Deno.test("reserved: the network's list and every registry code, in upper case", () => {
  for (const net of [TESTNET, MAINNET]) {
    const reserved = reservedSymbols(net);
    for (const code of net.assets.map((a) => a.code)) assert(reserved.includes(code), `${net.name} ${code}`);
    for (const s of net.reservedSymbols) assert(reserved.includes(s.toUpperCase()), `${net.name} ${s}`);
    assertEquals(reserved.length, new Set(reserved).size, "no duplicates");
  }
});

Deno.test("a ticker looks reserved when it folds to a reserved one's fold", () => {
  for (const s of ["XLM", "xlm", "XIM", "X1M", "USDC", "U5DC", "USDĆ", "USD\u0421", "EURC", "BTC", "8TC", "MON", "M0N", "DYOR", "DY0R", "AQUA"]) {
    assert(symbolLooksReserved(s, TESTNET), s);
  }
  for (const s of ["ECAT", "CHECK", "XLMM", "USD", "MOON", "DYORX", "GRAD", "FULL", ""]) assert(!symbolLooksReserved(s, TESTNET), s);
});

Deno.test("a look-alike names the reserved ticker it reads as, never its own: what its warning says it isn't", () => {
  const cases: [string, string | null][] = [
    ["U5DC", "USDC"], ["USDĆ", "USDC"], ["USD\u0421", "USDC"], ["usdc", "USDC"], ["USDC", "USDC"], ["X1M", "XLM"], ["XIM", "XLM"],
    ["8TC", "BTC"], ["M0N", "MON"], ["DY0R", "DYOR"], ["ECAT", null], ["XLMM", null], ["", null],
  ];
  for (const [symbol, code] of cases) {
    assertEquals(imitatedSymbol(symbol, TESTNET), code, symbol);
    assertEquals(symbolLooksReserved(symbol, TESTNET), code !== null, symbol);
  }
  // A row says it only when it is a look-alike: the indexer's verdict for a launch.
  assertEquals(imitates("U5DC", true, TESTNET), { imitates: "USDC" });
  assertEquals(imitates("U5DC", false, TESTNET), {}, "a row that isn't a look-alike says nothing");
  assertEquals(imitates("ECAT", true, TESTNET), {}, "flagged under a reserved list that no longer has it: its own code stands");
});

Deno.test("create and metadata: tickers of 2–10 of A–Z and 0–9, refused when they look reserved; names of at most 32 bytes", () => {
  assertEquals(launchSymbol(" ecat "), "ECAT");
  assertEquals(launchSymbol("AB"), "AB");
  assertEquals(launchSymbol("ABCDEFGHIJ"), "ABCDEFGHIJ");
  for (const s of ["A", "ABCDEFGHIJK", "EC-AT", "ÉCAT", "", undefined, 7]) assertEquals(code(() => launchSymbol(s)), [400, "bad_symbol"], String(s));
  for (const s of ["XLM", "U5DC", "x1m", "USDC"]) assertEquals(code(() => launchSymbol(s)), [400, "look_alike_symbol"], s);
  assertEquals(launchName("  E2E Cat "), "E2E Cat");
  assertEquals(launchName("a".repeat(32)), "a".repeat(32));
  // 16 two-byte letters fit; one more byte doesn't. Emoji are four bytes each.
  assertEquals(launchName("é".repeat(16)), "é".repeat(16));
  assertThrows(() => launchName("é".repeat(16) + "x"), ApiError, "at most 32 bytes");
  assertThrows(() => launchName("🐱".repeat(9)), ApiError, "at most 32 bytes");
  assertThrows(() => launchName("   "), ApiError, "Name: 1–32 characters.");
  assertThrows(() => launchName(undefined), ApiError, "Name: 1–32 characters.");
});

Deno.test("names refuse control and invisible formatting characters, keep an emoji's joiners, and are composed (NFC) before their 32 bytes are counted", () => {
  const hidden = [
    "E2E\u202eCat", // a right-to-left override
    "\u2066Cat\u2069", // a left-to-right isolate and its end
    "Cat\u200bx", // a zero-width space
    "Ca\u200dt", // a zero-width joiner between letters
    "Ca\u200ct", // a zero-width non-joiner
    "Cat\u0007", // a control (bell)
    "Cat\tx",
    "Cat\nx", // a name is one line
    "Cat\u0085x", // a C1 control (next line)
    "Cat\u2028x", // the line separator
    "Cat\u2029x", // the paragraph separator
    "C\ufeffat", // a byte-order mark inside the name
    "Cat\u00adx", // a soft hyphen
    "C\ud800at", // a lone surrogate
    "a\u200d🐈", // a joiner before an emoji, but after a letter
    "🐈\u200da", // a joiner after an emoji, but before a letter
    "🐈\u200d\u200d⬛", // two joiners in a row
  ];
  for (const s of hidden) assertEquals(code(() => launchName(s)), [400, "bad_name"], JSON.stringify(s));
  assertThrows(() => launchName("E2E\u202eCat"), ApiError, "Name: no control or invisible formatting characters.");
  // A joiner inside an emoji sequence is part of the emoji: a black cat, a technologist with a skin tone, a rainbow flag.
  for (const s of ["🐈\u200d⬛ Cat", "👩🏽\u200d💻", "🏳\ufe0f\u200d🌈 Pride"]) assert(launchName(s) === s, JSON.stringify(s));
  // Composed: an "e" and a combining accent are stored as one "é", so 16 of them are 32 bytes (48 as typed).
  assert(launchName("Cafe\u0301") === "Café");
  assert(launchName("e\u0301".repeat(16)) === "é".repeat(16));
  // Composing can lengthen text too (U+0958 composes to two characters): the 32 bytes are counted after it. Five fit
  // (30 bytes composed), six don't (36 composed, 18 as typed).
  assert(launchName("\u0958".repeat(5)) === "\u0915\u093c".repeat(5));
  assertThrows(() => launchName("\u0958".repeat(6)), ApiError, "at most 32 bytes");
});
