/**
 * File names as people see them: one Unicode form (NFC), no invisible format
 * characters that change how the name reads, and a length limit. The SQL side
 * (`src/sql/file-name-sql.ts`) renders the same rules from the same ranges, so
 * a name the client accepts is the name the database stores.
 */

import type { DbError } from "../core/errors.ts";
import type { Result } from "../core/result.ts";

import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";

/** The most characters (code points) a file name holds after NFC. */
export const FILE_NAME_MAX_LENGTH = 255;

/** An inclusive range of code points. */
export type CodePointRange = readonly [from: number, to: number];

/**
 * Code points a file name never holds: C0 and C1 controls, the line and
 * paragraph separators, and every format character (General_Category Cf,
 * Unicode 17), which includes the bidi controls that make `exe.pdf` read as
 * `fdp.exe`. Two Cf uses stay allowed: a zero width joiner between two
 * pictographs and the tag characters of a subdivision flag.
 */
export const FILE_NAME_FORBIDDEN: readonly CodePointRange[] = [
  [0x01, 0x1f],
  [0x7f, 0x9f],
  [0xad, 0xad],
  [0x6_00, 0x6_05],
  [0x6_1c, 0x6_1c],
  [0x6_dd, 0x6_dd],
  [0x7_0f, 0x7_0f],
  [0x8_90, 0x8_91],
  [0x8_e2, 0x8_e2],
  [0x18_0e, 0x18_0e],
  [0x20_0b, 0x20_0f],
  [0x20_28, 0x20_2e],
  [0x20_60, 0x20_64],
  [0x20_66, 0x20_6f],
  [0xfe_ff, 0xfe_ff],
  [0xff_f9, 0xff_fb],
  [0x1_10_bd, 0x1_10_bd],
  [0x1_10_cd, 0x1_10_cd],
  [0x1_34_30, 0x1_34_3f],
  [0x1_bc_a0, 0x1_bc_a3],
  [0x1_d1_73, 0x1_d1_7a],
  [0xe_00_01, 0xe_00_01],
  [0xe_00_20, 0xe_00_7f],
];

/**
 * Pictographs a zero width joiner may join: the emoji blocks and the symbols
 * that have an emoji presentation.
 */
const PICTOGRAPHS: readonly CodePointRange[] = [
  [0xa9, 0xa9],
  [0xae, 0xae],
  [0x20_3c, 0x20_3c],
  [0x20_49, 0x20_49],
  [0x21_22, 0x21_22],
  [0x21_39, 0x21_39],
  [0x21_90, 0x2b_ff],
  [0x30_30, 0x30_30],
  [0x30_3d, 0x30_3d],
  [0x32_97, 0x32_97],
  [0x32_99, 0x32_99],
  [0x1_f0_00, 0x1_fa_ff],
];

/** Variation selector 16, which may sit between a pictograph and a joiner. */
const EMOJI_PRESENTATION = 0xfe_0f;
const ZERO_WIDTH_JOINER = 0x20_0d;
const BLACK_FLAG = 0x1_f3_f4;
const TAG_FIRST = 0xe_00_20;
const TAG_LAST = 0xe_00_7e;
const CANCEL_TAG = 0xe_00_7f;

const hex = (code: number): string => code.toString(16).toUpperCase();

/** One range in JavaScript regular expression syntax (`u` flag). */
const jsRange = ([from, to]: CodePointRange): string =>
  from === to ? `\\u{${hex(from)}}` : `\\u{${hex(from)}}-\\u{${hex(to)}}`;

const jsClass = (ranges: readonly CodePointRange[]): string =>
  `[${ranges.map(jsRange).join("")}]`;

/** A code point in Postgres advanced regular expression syntax. */
const pgCode = (code: number): string =>
  code <= 0xff_ff
    ? `\\u${hex(code).padStart(4, "0")}`
    : `\\U${hex(code).padStart(8, "0")}`;

const pgRange = ([from, to]: CodePointRange): string =>
  from === to ? pgCode(from) : `${pgCode(from)}-${pgCode(to)}`;

const pgClass = (ranges: readonly CodePointRange[]): string =>
  `[${ranges.map(pgRange).join("")}]`;

/** The patterns in one syntax: allowed joiners, flag tags, forbidden points. */
export interface FileNamePatterns {
  /** A zero width joiner between two pictographs. */
  readonly joiner: string;
  /** A subdivision flag: the black flag, tag letters and a cancel tag. */
  readonly flag: string;
  /** Any forbidden code point left once the two above are removed. */
  readonly forbidden: string;
}

const patternsOf = (
  klass: (ranges: readonly CodePointRange[]) => string,
  code: (point: number) => string,
): FileNamePatterns => ({
  joiner: `(?<=${klass([...PICTOGRAPHS, [EMOJI_PRESENTATION, EMOJI_PRESENTATION]])})${code(ZERO_WIDTH_JOINER)}(?=${klass(PICTOGRAPHS)})`,
  flag: `${code(BLACK_FLAG)}${klass([[TAG_FIRST, TAG_LAST]])}+${code(CANCEL_TAG)}`,
  forbidden: klass(FILE_NAME_FORBIDDEN),
});

/** The rules as Postgres regular expressions, for `src/sql/file-name-sql.ts`. */
export const FILE_NAME_PG_PATTERNS: FileNamePatterns = patternsOf(
  pgClass,
  pgCode,
);

const JS_PATTERNS = patternsOf(jsClass, (point) => `\\u{${hex(point)}}`);
const JOINER = new RegExp(JS_PATTERNS.joiner, "gu");
const FLAG = new RegExp(JS_PATTERNS.flag, "gu");
const FORBIDDEN = new RegExp(JS_PATTERNS.forbidden, "u");

/** Why `normalizeFileName` refused a name, the `hint` of its error. */
export type FileNameProblem =
  | "FILE_NAME_EMPTY"
  | "FILE_NAME_TOO_LONG"
  | "FILE_NAME_INVALID_CHARACTER";

/**
 * The name in NFC, or an `invalid_input` error whose hint says why: a blank
 * name, more than `FILE_NAME_MAX_LENGTH` characters, an unpaired surrogate, a
 * control character, or a format character such as a bidi override. A zero
 * width joiner inside an emoji sequence and the tags of a subdivision flag
 * stay. The database runs the same rules on insert and rename, so calling this
 * first only moves the error closer to the user.
 */
export function normalizeFileName(name: string): Result<string> {
  if (!name.isWellFormed()) {
    return err(problem("FILE_NAME_INVALID_CHARACTER", "unpaired surrogate"));
  }

  const normalized = name.normalize("NFC");

  if (normalized.trim() === "") {
    return err(problem("FILE_NAME_EMPTY", "a file name can't be blank"));
  }

  if (codePoints(normalized) > FILE_NAME_MAX_LENGTH) {
    return err(
      problem(
        "FILE_NAME_TOO_LONG",
        `a file name holds at most ${FILE_NAME_MAX_LENGTH} characters`,
      ),
    );
  }

  const bare = normalized.replaceAll(JOINER, "").replaceAll(FLAG, "");
  const found = FORBIDDEN.exec(bare);

  if (found !== null) {
    const point = found[0].codePointAt(0) ?? 0;

    return err(
      problem(
        "FILE_NAME_INVALID_CHARACTER",
        `a file name can't hold U+${hex(point).padStart(4, "0")}`,
      ),
    );
  }

  return ok(normalized);
}

/** Counts code points, the unit Postgres `length()` counts. */
export function codePoints(text: string): number {
  let count = 0;
  let index = 0;

  while (index < text.length) {
    index += (text.codePointAt(index) ?? 0) > 0xff_ff ? 2 : 1;
    count += 1;
  }

  return count;
}

const problem = (hint: FileNameProblem, message: string): DbError =>
  dbError("invalid_input", message, { hint });
