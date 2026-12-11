/**
 * Emoji as one canonical string: NFC, the fully qualified form (with the
 * variation selectors emoji-test.txt lists) and only RGI sequences, so 👍 and
 * the same thumb without a selector count as one reaction. The table comes from
 * `emoji-data.ts`, generated from a pinned Unicode release; the reactions
 * module renders the same table into SQL.
 */

import { RGI_EMOJI_TABLE } from "./emoji-data.ts";

const TONES = /[\u{1F3FB}-\u{1F3FF}]/gu;
const SELECTORS = /[︎️]/gu;

/** A custom emoji reference, `:party_parrot:`. */
export const EMOJI_SHORTCODE: RegExp = /^:[a-z0-9_+-]{1,32}:$/;

/** The table entry without variation selectors, as the lookup key. */
const bareOf = (value: string): string => value.replaceAll(SELECTORS, "");

let table: ReadonlyMap<string, string> | undefined;

/**
 * The RGI table keyed by each sequence without its variation selectors. An
 * entry with `%` stands for every skin tone in that place.
 */
export function rgiEmojiTable(): ReadonlyMap<string, string> {
  table ??= new Map(
    RGI_EMOJI_TABLE.split(" ").map((entry) => [bareOf(entry), entry] as const),
  );

  return table;
}

/** Puts the tones of `source`, in order, into the `%` places of `entry`. */
const withTones = (entry: string, source: string): string => {
  const tones = source.match(TONES) ?? [];
  let index = 0;

  return entry.replaceAll("%", () => {
    const tone = tones[index] ?? "";

    index += 1;

    return tone;
  });
};

/**
 * The canonical form of a reaction: a `:shortcode:` as given, or the fully
 * qualified RGI sequence for an emoji in any qualification and Unicode
 * normalization form. `undefined` for anything else, such as text, an
 * unqualified sequence that is not RGI, or two emoji in one string.
 */
export function normalizeEmoji(value: string): string | undefined {
  const text = value.normalize("NFC").trim();

  if (EMOJI_SHORTCODE.test(text)) {
    return text;
  }

  const rgi = rgiEmojiTable();
  const bare = bareOf(text);
  const exact = rgi.get(bare);

  if (exact !== undefined) {
    return exact.includes("%") ? undefined : exact;
  }

  const toned = rgi.get(bare.replaceAll(TONES, "%"));

  return toned === undefined ? undefined : withTones(toned, text);
}

/** Whether `value` is exactly one fully qualified RGI emoji sequence. */
export function isRgiEmoji(value: string): boolean {
  return !EMOJI_SHORTCODE.test(value) && normalizeEmoji(value) === value;
}
