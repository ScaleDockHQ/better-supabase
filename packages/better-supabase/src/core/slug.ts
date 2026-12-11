/**
 * Letters that compatibility decomposition (NFKD) keeps whole, mapped to the
 * ASCII letters a reader would type for them. Both cases, so the mapping does
 * not depend on the database's lower().
 */
export const TAG_SLUG_LETTERS: readonly (readonly [string, string])[] = [
  ["ø", "o"],
  ["Ø", "O"],
  ["ł", "l"],
  ["Ł", "L"],
  ["đ", "d"],
  ["Đ", "D"],
  ["ħ", "h"],
  ["Ħ", "H"],
  ["ı", "i"],
  ["ð", "d"],
  ["Ð", "D"],
  ["ß", "ss"],
  ["ẞ", "SS"],
  ["æ", "ae"],
  ["Æ", "AE"],
  ["œ", "oe"],
  ["Œ", "OE"],
  ["þ", "th"],
  ["Þ", "TH"],
];

/**
 * The combining mark blocks NFKD splits accents into, as code point ranges. The
 * SQL side writes the same ranges as a regular expression class.
 */
export const TAG_SLUG_MARKS: readonly (readonly [number, number])[] = [
  [0x03_00, 0x03_6f],
  [0x1a_b0, 0x1a_ff],
  [0x1d_c0, 0x1d_ff],
  [0x20_d0, 0x20_ff],
  [0xfe_20, 0xfe_2f],
];

const isMark = (char: string): boolean => {
  const code = char.codePointAt(0) ?? 0;

  return TAG_SLUG_MARKS.some(([low, high]) => code >= low && code <= high);
};

/**
 * The slug the tags block derives from a name: compatibility decomposition
 * (NFKD) so a fullwidth letter or a ligature reads as plain letters, combining
 * marks dropped, the letters NFKD keeps whole (such as ø, ł and ß) spelled out,
 * then lowercase ASCII letters and digits joined by single hyphens.
 * `tagSlug("Café Ｎｏｉｒ")` is `cafe-noir`. The `create_tag` SQL derives the same
 * slug, so a client can show it before saving.
 */
export function tagSlug(name: string): string {
  let text = "";

  // A for...of loop walks code points, so a mark outside the BMP stays whole.
  for (const char of name.normalize("NFKD")) {
    if (!isMark(char)) {
      text += char;
    }
  }

  for (const [from, to] of TAG_SLUG_LETTERS) {
    text = text.replaceAll(from, to);
  }

  return text
    .toLowerCase()
    .replaceAll(/[^a-z0-9]+/gu, "-")
    .replaceAll(/^-+|-+$/gu, "");
}
