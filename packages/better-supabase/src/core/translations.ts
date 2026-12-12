/** The value of a translatable column: text per locale, keyed by BCP 47 tag. */
export type Translations = Readonly<Record<string, string>>;

const LOCALE = /^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*$/;

/** Whether `tag` has the shape the database accepts as a translation key. */
export function isLocaleTag(tag: string): boolean {
  return LOCALE.test(tag);
}

/** `nl-BE` as `["nl-BE", "nl"]`: the tag, then each shorter tag. */
function withParents(tag: string): readonly string[] {
  const parts = tag.split("-");

  return parts.map((_, index) =>
    parts.slice(0, parts.length - index).join("-"),
  );
}

/**
 * The locales to try for `locale`, most specific first: the tag and its parents
 * (`nl-BE`, `nl`), then each fallback and its parents, without repeats. Tags
 * compare without case, as the database does.
 */
export function localeChain(
  locale: string | null | undefined,
  fallback: readonly string[] = [],
): readonly string[] {
  const seen = new Set<string>();
  const chain: string[] = [];

  for (const tag of [locale, ...fallback]) {
    if (tag === undefined || tag === null || !isLocaleTag(tag)) {
      continue;
    }

    for (const each of withParents(tag)) {
      const key = each.toLowerCase();

      if (!seen.has(key)) {
        seen.add(key);
        chain.push(each);
      }
    }
  }

  return chain;
}

/**
 * The text of `value` for `locale`, falling back through the parents of the tag
 * and then `fallback` (ADR 1381), or `undefined` when no locale of the chain
 * has text. A blank translation counts as missing, so an untranslated field
 * shows the fallback instead of an empty string. This is what
 * `public.bsb_translate` does in the database.
 */
export function translate(
  value: Translations | null | undefined,
  locale: string | null | undefined,
  fallback: readonly string[] = [],
): string | undefined {
  if (value === null || value === undefined) {
    return undefined;
  }

  const keys = new Map(
    Object.entries(value).map(([key, text]) => [key.toLowerCase(), text]),
  );

  for (const tag of localeChain(locale, fallback)) {
    const text = keys.get(tag.toLowerCase());

    if (text !== undefined && text.trim() !== "") {
      return text;
    }
  }

  return undefined;
}

/** The column names of an export: `name:en`, `name:nl-BE`. */
export function translationColumns(
  column: string,
  locales: readonly string[],
): readonly string[] {
  return locales.map((locale) => `${column}:${locale}`);
}

/**
 * Spreads a translatable column into one export column per locale, in `locales`
 * order (`name:en`, `name:nl`), for a CSV or a spreadsheet. A locale the value
 * lacks is an empty string, and locales outside `locales` are dropped.
 */
export function exportTranslations(
  column: string,
  value: Translations | null | undefined,
  locales: readonly string[],
): Readonly<Record<string, string>> {
  return Object.fromEntries(
    locales.map((locale) => [`${column}:${locale}`, value?.[locale] ?? ""]),
  );
}

/**
 * Gathers the `name:<locale>` entries of an import row into one value for
 * `column`, leaving the other entries as they are. Empty cells are skipped, so
 * a blank column does not erase a translation; `value` is `undefined` when the
 * row has no entry for the column. A header whose locale is malformed is
 * returned in `rejected`.
 */
export function importTranslations(
  column: string,
  row: Readonly<Record<string, unknown>>,
): {
  readonly value: Translations | undefined;
  readonly rest: Readonly<Record<string, unknown>>;
  readonly rejected: readonly string[];
} {
  const prefix = `${column}:`;
  const value: Record<string, string> = {};
  const rest: Record<string, unknown> = {};
  const rejected: string[] = [];
  let found = false;

  for (const [key, cell] of Object.entries(row)) {
    if (!key.startsWith(prefix)) {
      rest[key] = cell;

      continue;
    }

    const locale = key.slice(prefix.length);

    if (!isLocaleTag(locale)) {
      rejected.push(key);

      continue;
    }

    found = true;

    if (typeof cell === "string" && cell.trim() !== "") {
      value[locale] = cell;
    }
  }

  return { value: found ? value : undefined, rest, rejected };
}
