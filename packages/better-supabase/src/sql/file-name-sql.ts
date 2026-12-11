import { sqlString } from "../core/template.ts";
import { FILE_NAME_PG_PATTERNS } from "../text/file-name.ts";
import { fail } from "./shared.ts";

const { joiner, flag, forbidden } = FILE_NAME_PG_PATTERNS;

/**
 * `value` with the allowed joiners and flag tags taken out, so what is left
 * holds a forbidden code point only when the name does.
 */
const bareName = (value: string): string =>
  `regexp_replace(regexp_replace(${value}, ${sqlString(joiner)}, '', 'g'), ${sqlString(flag)}, '', 'g')`;

/**
 * PL/pgSQL statements that put `target` (a variable or `new.<column>`) in NFC
 * and raise `hint` when it holds a control or format character, the rules of
 * `normalizeFileName` in `src/text/file-name.ts`. The column's own check keeps
 * the length limit, which counts the normalized name.
 */
export function normalizeFileNameSql(
  target: string,
  hint: string,
  indent = "  ",
): string {
  return `${indent}${target} := normalize(${target}, NFC);
${indent}if ${bareName(target)} ~ ${sqlString(forbidden)} then
${indent}  ${fail(hint, "a file name can't hold control or format characters such as bidi overrides", "22023")}
${indent}end if;`;
}

/**
 * An expression for the upgrade step: `value` in NFC with the forbidden code
 * points dropped, the allowed joiners and flag tags kept. A name that ends up
 * blank becomes `fallback`.
 */
export function repairedFileNameSql(value: string, fallback: string): string {
  const kept = `regexp_replace(normalize(${value}, NFC), ${sqlString(`(${joiner})|(${flag})|${forbidden}`)}, '\\1\\2', 'g')`;

  return `coalesce(nullif(btrim(${kept}), ''), ${sqlString(fallback)})`;
}

/** A condition true for a stored name that `repairedFileNameSql` would change. */
export function fileNameNeedsRepairSql(value: string): string {
  return `(${value} is not nfc normalized or ${bareName(value)} ~ ${sqlString(forbidden)})`;
}
