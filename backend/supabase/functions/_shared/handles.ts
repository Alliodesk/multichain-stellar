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
//   checks also read the fold in wider ways (readings): the other digits people write for letters (2 as Z, 3 as E, 4
//   as A, 6 and 9 as G, 7 as T), and with them "rn" as m, "vv" as w and "cl" as d (the fold has already made L an I,
//   so "cl", "c1" and "ci" all read as CI there), so "4dmin", "mod3rator", "st3llar" and "clyorhq" are reserved too.
//   Only these checks read it so: the fold itself, its uniqueness and the migration's check stay as they are, since
//   "b4" and "ba" are two different handles.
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

const RESERVED_FOLDS = new Set<string>(RESERVED_NAMES.map(handleFold));
const RESERVED_PART_FOLDS = RESERVED_PARTS.map(handleFold);
const BLOCKED_FOLDS = BLOCKED_ROT13.map((w) => handleFold(rot13(w)));

/** The digits the fold leaves as they are, read as the letters people write them for to slip a name or a word past a
 *  list ("4dmin", "st3llar", "h1tl3r"). */
const WIDER_DIGITS: Record<string, string> = { "2": "Z", "3": "E", "4": "A", "6": "G", "7": "T", "9": "G" };

/** The ways the reserved and blocked checks read `fold`: as it is; with WIDER_DIGITS read as their letters; and wider
 *  still, with those digits and then the letter pairs drawn like one letter read as that letter: "RN" as M, "VV" as W,
 *  and "CI" as D (the fold has made every L an I, so "CI" is how "cl", "c1" and "ci" all read, and "cl" is drawn like
 *  "d": "clyorhq"). The names and words they are matched against are letters alone, folded as above, so the digits
 *  change nothing in them, and the pairs are read on the handle's side only. The reading with the digits alone keeps
 *  a name or word that holds one of those pairs found when it is spelled with digits ("0ffici4l", whose "CI" the
 *  widest reading would make a D; "st3llarnetwork"), and matching the fold as it is keeps it found as it is written;
 *  neither turns such a word into a shorter one found inside ordinary handles. Over an English word list, the "CI"
 *  reading refuses no word the other readings pass ("clara", "cyclist", "social", "decimal" stay ordinary handles). */
function readings(fold: string): string[] {
  const digits = fold.replace(/[234679]/g, (d) => WIDER_DIGITS[d]);
  const pairs = digits.replace(/RN/g, "M").replace(/VV/g, "W").replace(/CI/g, "D");
  return [...new Set([fold, digits, pairs])];
}

/** A handle as typed, trimmed, composed and lowercased, or null when it can't be one (not text, longer than RAW_MAX,
 *  an invisible character, or outside HANDLE once lowercased, or underscores alone). */
export function normalizeHandle(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > RAW_MAX) return null;
  const trimmed = raw.trim().normalize("NFC");
  if (hasHidden(trimmed, false)) return null;
  const handle = trimmed.toLowerCase();
  return HANDLE.test(handle) && /[a-z0-9]/.test(handle) ? handle : null;
}

/** Why the handle `handle` (normalized) can't be had whoever asks, or null: "reserved" when its fold, read any of the
 *  ways readings gives, is a reserved name's or contains a reserved part's, "blocked" when it contains a blocked
 *  word's. */
export function handleRefusal(handle: string): HandleRefusal | null {
  const reads = readings(handleFold(handle));
  if (reads.some((r) => RESERVED_FOLDS.has(r) || RESERVED_PART_FOLDS.some((part) => r.includes(part)))) return "reserved";
  if (reads.some((r) => BLOCKED_FOLDS.some((word) => r.includes(word)))) return "blocked";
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
