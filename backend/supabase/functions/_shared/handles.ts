// Public profiles' @handles (docs/DESIGN-stellar-parity.md §6.19; docs/API-lite.md §18). A handle is the public name
// shown beside an account's launches, trades and holdings instead of its short G… address, so the server decides what
// may be one; the phone checks the format only, and shows the server's reasons in plain words.
//
// - Written as the user types it, a handle is trimmed and composed (NFC), refused when it holds a control, format or
//   other invisible character (launch_metadata.ts hasHidden, the launches' own check), then lowercased. What is left
//   must be 3 to 20 of a-z, 0-9 and _, with at least one letter or digit (a handle of underscores alone reads as
//   nothing). Anything else is 400 bad_handle with detail.reason "format". While the format is ASCII alone it refuses
//   every invisible character, and every character NFC would change, by itself: the composition and the invisible
//   check are there so the rule stays whole if the format ever takes more than ASCII.
// - Its fold is how it reads: the upper-cased handle with its underscores removed, through symbols.ts foldSymbol (0
//   reads as O, 1 and L as I, 5 as S, 8 as B), so "dy0rhq", "DyorHQ" and "d_y_o_r_h_q" all fold to DYORHQ. Two handles
//   with one fold read alike, and only one account may hold a fold (lite.profiles.handle_fold, unique; the migration
//   checks the fold against the handle). handleFold is the one place it is worked out.
// - Refused as "reserved": a fold equal to one of RESERVED_NAMES' folds (the names staff and the platform answer to),
//   or containing one of RESERVED_PARTS' (so "dyorhq_support" and "the_admin" can't pass for DyorHQ's own accounts).
//   RESERVED_NAMES also names compounds that pass for the platform's or the network's own accounts ("stellarhq",
//   "securityteam", "noreply"), each matched whole, never as a part, so "stellarfan" stays an ordinary handle.
//   Refused as "blocked": a fold that contains a word of a short list of slurs and profanity, kept here in ROT13 so the
//   source doesn't spell them out, each folded the same way. Each is 400 bad_handle with that detail.reason. These two
//   checks read the fold wider (reading, lookAlikes): with the other digits people write for letters (2 as Z, 3 as E,
//   4 as A, 6 and 9 as G, 7 as T), and with each M, W and D of a name or word also found as the pair drawn like it,
//   "rn", "vv" and "cl" (the fold has already made L an I, so "cl", "c1" and "ci" all read as CI there), letter by
//   letter, so "4dmin", "mod3rator", "st3llar", "clyorhq", "clyor_news" and "stellarnetvvork" are reserved too. Only
//   these checks read it so: the fold itself, its uniqueness and the migration's check stay as they are, since "b4"
//   and "ba" are two different handles.
// - Refused as "taken" (409 handle_taken): another account's handle has the fold. As "held" (409 handle_taken): the
//   fold is held for another account, which gave that handle up less than HOLD_DAYS ago and may take it back
//   (lite.handle_holds; profiles.ts).
// The checks a request can make without the database (format, reserved, blocked) are here; taken and held are
// profiles.ts's, under the lock that sets the handle.
import { ApiError, bad } from "./http.ts";
import { hasHidden } from "./launch_metadata.ts";
import { foldSymbol } from "./symbols.ts";

/** A handle once trimmed, composed and lowercased. */
export const HANDLE = /^[a-z0-9_]{3,20}$/;
/** How long after an account's handle is set, changed, cleared or deleted with its profile it may next be set,
 *  changed or cleared: a day. The first handle an account ever sets is never held back (profiles.ts). */
export const HANDLE_COOLDOWN_MS = 24 * 60 * 60 * 1000;
/** How long a handle given up (changed, cleared, or deleted with the profile) stays held for the account that gave it
 *  up. */
export const HOLD_DAYS = 14;
/** The longest text read as a handle at all: anything longer is "format" without being composed or looked at. */
const RAW_MAX = 100;

/** Why a handle can't be had. The first three are the handle's own (400 bad_handle), the last two the database's (409
 *  handle_taken); GET /v1/handle/:handle/available answers each as its `reason`. */
export type HandleRefusal = "format" | "reserved" | "blocked";
export type HandleConflict = "taken" | "held";

/** Names no handle may read as: DyorHQ, its staff and the platform's roles, and words a client could take for no name;
 *  then compounds of them, and of the network's own names (Stellar, the SDF), that read as an account of the platform,
 *  the network or their staff, or as a notice from them. Each is matched whole, by its fold, never as a part of a
 *  longer handle: "stellar" inside a handle ("stellarfan", "stellar_jo") is how people name themselves after the
 *  network, so only the compounds named here are refused. A compound some part already refuses ("teamdyor", by
 *  "dyor") is named all the same, so it stays refused whatever becomes of the parts. */
export const RESERVED_NAMES = [
  "dyorhq",
  "dyor",
  "admin",
  "administrator",
  "support",
  "stellar",
  "official",
  "moderator",
  "mod",
  "help",
  "team",
  "staff",
  "security",
  "system",
  "root",
  "api",
  "null",
  "undefined",
  "everyone",
  // Compounds.
  "stellarhq",
  "stellarorg",
  "stellarfoundation",
  "stellarteam",
  "stellardev",
  "stellarmod",
  "stellarstaff",
  "stellarhelp",
  "stellarsecurity",
  "stellarnetwork",
  "sdf",
  "sdfteam",
  "teamdyor",
  "securityteam",
  "securityalert",
  "securitynotice",
  "helpdesk",
  "helpcenter",
  "helpteam",
  "modteam",
  "staffteam",
  "staffhelp",
  "systemnotice",
  "systemalert",
  "noreply",
  "donotreply",
] as const;

/** Names no handle may contain, folded: each passes for DyorHQ's own accounts wherever it stands in a handle. */
export const RESERVED_PARTS = ["dyorhq", "dyor", "admin", "official", "support", "moderator"] as const;

/** Slurs and profanity no handle may contain, in ROT13 (a↔n, b↔o, …), so the source doesn't spell them out. Each is
 *  folded like a handle and matched anywhere in a handle's fold. The list is short on purpose: a word that sits
 *  inside common names or words (as many short ones do) would refuse handles nobody meant as an insult. */
const BLOCKED_ROT13 = [
  "avttre",
  "avttn",
  "snttbg",
  "ergneq",
  "genaal",
  "jrgonpx",
  "xvxr",
  "puvax",
  "shpx",
  "phag",
  "juber",
  "ovgpu",
  "fyhg",
  "cbea",
  "uvgyre",
  "nffubyr",
  "onfgneq",
  "qvpxurnq",
  "pbpxfhpxre",
  "wvmm",
];

/** `text` with each ASCII letter moved 13 places (ROT13, its own inverse). Tests use it to name a blocked word
 *  without spelling it out. */
export function rot13(text: string): string {
  return text.replace(/[a-z]/gi, (c) => {
    const base = c <= "Z" ? 65 : 97;
    return String.fromCharCode(((c.charCodeAt(0) - base + 13) % 26) + base);
  });
}

/** How `handle` reads (lowercase handle in, upper case out): its underscores removed, then symbols.ts foldSymbol. For a
 *  handle of a-z, 0-9 and _ that is the upper case with 0→O, 1→I, L→I, 5→S and 8→B, which the migration's check
 *  repeats in SQL (translate(upper(replace(handle, '_', '')), '01L58', 'OIISB')). */
export function handleFold(handle: string): string {
  return foldSymbol(handle.toUpperCase().replace(/_/g, ""));
}

/** The digits the fold leaves as they are, read as the letters people write them for to slip a name or a word past a
 *  list ("4dmin", "st3llar", "h1tl3r"). With the fold's own (0, 1, 5, 8), every digit then reads as a letter. */
const WIDER_DIGITS: Record<string, string> = { "2": "Z", "3": "E", "4": "A", "6": "G", "7": "T", "9": "G" };

/** How the reserved and blocked checks read a fold: with WIDER_DIGITS read as their letters, so letters alone. A
 *  name or a word holds no digit (each entry is read the same way before it is matched, lookAlikes), so a digit can
 *  only stand for a letter, never be one of a name's own, and reading every digit as a letter never hides a match:
 *  whatever the fold as written holds, this reading holds too. */
function reading(fold: string): string {
  return fold.replace(/[234679]/g, (d) => WIDER_DIGITS[d]);
}

/** The letters drawn like a pair of others, and that pair as a handle's reading holds it: "rn" is drawn like m, "vv"
 *  like w, and "cl" like d (the fold has made every L an I, so "CI" is how "cl", "c1" and "ci" all read). */
const DRAWN_ALIKE: Record<string, string> = { M: "RN", W: "VV", D: "CI" };

/** A name's or word's pattern, matched against a handle's reading (above): the name folded and read like a handle,
 *  then letter by letter, each letter as itself, and each M, W or D also as the pair drawn like it (DRAWN_ALIKE); the
 *  whole reading when `whole`, else anywhere in it. Matching letter by letter is what keeps a name's own letters its
 *  own: a pair is read as one letter only where the name has that letter. Read the other way, the whole handle
 *  rewritten first with every pair as its letter, a look-alike could eat a letter of the name: "clyor_news" reads
 *  CIYORNEWS, whose RN would become M (CIYOMEWS) and hide the "dyor" in front of it, and "stellarnetvvork" would
 *  lose stellarnetwork's own RN to an M along with its VV. A name that holds such a pair as letters of its own
 *  (official's CI, stellarnetwork's RN) is still found as it is written, since each of its letters also matches
 *  itself. Over an English word list this refuses no word the whole-handle readings passed. */
function lookAlikes(name: string, whole: boolean): RegExp {
  const letters = [...reading(handleFold(name))].map((c) => (DRAWN_ALIKE[c] ? `(?:${c}|${DRAWN_ALIKE[c]})` : c)).join("");
  return new RegExp(whole ? `^${letters}$` : letters);
}

const RESERVED_NAME_PATTERNS = RESERVED_NAMES.map((n) => lookAlikes(n, true));
const RESERVED_PART_PATTERNS = RESERVED_PARTS.map((p) => lookAlikes(p, false));
const BLOCKED_PATTERNS = BLOCKED_ROT13.map((w) => lookAlikes(rot13(w), false));

/** A handle as typed, trimmed, composed and lowercased, or null when it can't be one (not text, longer than RAW_MAX,
 *  an invisible character, or outside HANDLE once lowercased, or underscores alone). */
export function normalizeHandle(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > RAW_MAX) return null;
  const trimmed = raw.trim().normalize("NFC");
  if (hasHidden(trimmed, false)) return null;
  const handle = trimmed.toLowerCase();
  return HANDLE.test(handle) && /[a-z0-9]/.test(handle) ? handle : null;
}

/** Why the handle `handle` (normalized) can't be had whoever asks, or null: "reserved" when its fold, read with every
 *  digit as a letter (reading), is a reserved name's or contains a reserved part's, letter by letter with each M, W
 *  and D also found as "rn", "vv" and "cl" (lookAlikes); "blocked" when it contains a blocked word's the same way. */
export function handleRefusal(handle: string): HandleRefusal | null {
  const read = reading(handleFold(handle));
  if (RESERVED_NAME_PATTERNS.some((p) => p.test(read)) || RESERVED_PART_PATTERNS.some((p) => p.test(read))) return "reserved";
  if (BLOCKED_PATTERNS.some((p) => p.test(read))) return "blocked";
  return null;
}

/** What the database is asked about a handle that passes its own checks. */
export interface CheckedHandle {
  handle: string;
  fold: string;
}

/** The verdict on `raw` as GET /v1/handle/:handle/available gives it before the database: the handle and its fold, or
 *  why it can't be had. */
export function handleVerdict(raw: unknown): CheckedHandle | { refusal: HandleRefusal } {
  const handle = normalizeHandle(raw);
  if (handle === null) return { refusal: "format" };
  const refusal = handleRefusal(handle);
  return refusal ? { refusal } : { handle, fold: handleFold(handle) };
}

const REFUSALS: Record<HandleRefusal, string> = {
  format: "A handle is 3 to 20 letters, digits or underscores.",
  reserved: "That handle is reserved. Choose another.",
  blocked: "That handle isn't allowed. Choose another.",
};

/** `raw` as a handle a profile may take, or 400 bad_handle with detail.reason format, reserved or blocked. */
export function checkHandle(raw: unknown): CheckedHandle {
  const v = handleVerdict(raw);
  if ("refusal" in v) throw bad("bad_handle", REFUSALS[v.refusal], { reason: v.refusal });
  return v;
}

const CONFLICTS: Record<HandleConflict, string> = {
  taken: "That handle is taken. Choose another.",
  held: "That handle was just given up and is held for its owner for a while. Choose another.",
};

/** 409 handle_taken with detail.reason taken or held. */
export function handleTaken(reason: HandleConflict): ApiError {
  return new ApiError(409, "handle_taken", CONFLICTS[reason], { reason });
}
