/**
 * The canonical form of a BCP 47 language tag (`Intl.getCanonicalLocales`),
 * such as `en-US` for `EN-us`, or `undefined` when `tag` is not a well-formed
 * tag. Configure `options.locales` in this form: the database compares tags
 * without case but stores and serves the configured spelling.
 */
export function canonicalLocale(tag: string): string | undefined {
  try {
    return Intl.getCanonicalLocales(tag.trim())[0];
  } catch {
    return undefined;
  }
}

/** The tag in canonical form, or as given when it can't be read. */
export function localeArg(tag: string | undefined): string | null {
  return tag === undefined ? null : (canonicalLocale(tag) ?? tag);
}
