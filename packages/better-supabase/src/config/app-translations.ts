import type { AppColumnConfig, AppTableConfig } from "./types/app-tables.ts";

import { isLocaleTag } from "../core/translations.ts";

/** The canonical form of a BCP 47 tag, or `undefined` when it is malformed. */
function canonical(tag: string): string | undefined {
  try {
    return isLocaleTag(tag) ? Intl.getCanonicalLocales(tag)[0] : undefined;
  } catch {
    return undefined;
  }
}

/**
 * `tables.<t>.columns.<c>.translatable` and `.locales` checked. A translatable
 * column is a `jsonb` object of text per locale, so it can't also be a
 * reference, unique, a format, a select or bounded, and its only default is an
 * empty object.
 */
export function translatableOf(
  where: string,
  value: Readonly<Record<string, unknown>>,
  column: {
    readonly type: AppColumnConfig["type"];
    readonly default: unknown;
    readonly unique: boolean | undefined;
    readonly references: unknown;
    readonly format: unknown;
    readonly options: unknown;
    readonly min: unknown;
    readonly max: unknown;
    readonly identity: boolean | undefined;
    readonly encrypted: boolean | undefined;
  },
): Pick<AppColumnConfig, "locales" | "translatable"> {
  const { translatable, locales } = value;

  if (translatable !== undefined && typeof translatable !== "boolean") {
    throw new TypeError(`${where}.translatable must be true or false`);
  }

  if (locales !== undefined && translatable !== true) {
    throw new TypeError(
      `${where}.locales: a list of locales belongs to a translatable column; set translatable: true`,
    );
  }

  if (translatable !== true) {
    return translatable === undefined ? {} : { translatable };
  }

  if (column.type !== "jsonb") {
    throw new TypeError(
      `${where}.translatable: the texts are stored as jsonb; set type: "jsonb"`,
    );
  }

  const refused = (
    [
      ["unique", column.unique === true],
      ["references", column.references !== undefined],
      ["format", column.format !== undefined],
      ["options", column.options !== undefined],
      ["min", column.min !== undefined],
      ["max", column.max !== undefined],
      ["identity", column.identity === true],
      ["encrypted", column.encrypted === true],
      ["default", column.default !== undefined && column.default !== "'{}'"],
    ] as const
  ).find(([, set]) => set);

  if (refused !== undefined) {
    throw new TypeError(
      `${where}.translatable: a translatable column can't set ${refused[0]}${refused[0] === "default" ? " other than '{}'" : ""}; drop it or drop translatable`,
    );
  }

  if (locales === undefined) {
    return { translatable };
  }

  if (!Array.isArray(locales) || locales.length === 0) {
    throw new TypeError(`${where}.locales must be a non-empty list of locales`);
  }

  const checked = locales.map((each: unknown) => {
    const tag = typeof each === "string" ? canonical(each) : undefined;

    if (tag === undefined) {
      throw new TypeError(
        `${where}.locales: ${JSON.stringify(each)} is not a BCP 47 language tag such as "en" or "nl-BE"`,
      );
    }

    return tag;
  });

  if (new Set(checked).size !== checked.length) {
    throw new TypeError(`${where}.locales lists a locale twice`);
  }

  return { translatable, locales: checked };
}

/** The translatable columns of a table, in config order. */
export function translatableColumns(
  table: AppTableConfig,
): readonly (readonly [string, AppColumnConfig])[] {
  return Object.entries(table.columns ?? {}).filter(
    ([, column]) => column.translatable === true,
  );
}

/** Whether a table has a translatable column, and so `_localized` view columns. */
export function hasTranslations(table: AppTableConfig): boolean {
  return translatableColumns(table).length > 0;
}

/** The default locale of a translatable column: its first locale, or `en`. */
export function defaultLocale(column: AppColumnConfig): string {
  return column.locales?.[0] ?? "en";
}
