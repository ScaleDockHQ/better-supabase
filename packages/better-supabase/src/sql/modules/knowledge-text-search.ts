import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { asText } from "./over-app.ts";

const REGCONFIG = /^[a-z_]+$/;

/** `blocks.<name>.options.textSearch`: the text search configuration. */
export function textSearchConfig(ctx: BlockSqlContext): string {
  const config = ctx.text("textSearch", "simple");

  if (!REGCONFIG.test(config)) {
    throw new TypeError(
      `blocks.${ctx.module}.options.textSearch must be a text search configuration name, such as "english"`,
    );
  }

  return config;
}

/**
 * `blocks.<name>.options.languages`: the text search configurations a row may
 * name in its language column. `textSearch` is always the first, and the one a
 * row without a language gets.
 */
export function textSearchLanguages(ctx: BlockSqlContext): readonly string[] {
  const fallback = textSearchConfig(ctx);
  const raw = ctx.option("languages");

  if (raw === undefined) {
    return [fallback];
  }

  if (
    !Array.isArray(raw) ||
    raw.some((value) => typeof value !== "string" || !REGCONFIG.test(value))
  ) {
    throw new TypeError(
      `blocks.${ctx.module}.options.languages must be a list of text search configuration names, such as ["english", "dutch"]`,
    );
  }

  // SAFETY: the check above leaves only strings.
  return [...new Set([fallback, ...(raw as readonly string[])])];
}

const regconfig = (language: string): string =>
  `${sqlString(language)}::regconfig`;

/**
 * The tsvector of `text` in the row's language. `language` is the row's
 * language as text, or undefined when the table has no language column. Each
 * branch names its configuration as a constant, so the expression is immutable
 * and a generated column can hold it.
 */
function rowTsvector(
  languages: readonly string[],
  language: string | undefined,
  text: string,
): string {
  const [fallback = "simple", ...others] = languages;

  if (language === undefined || others.length === 0) {
    return `to_tsvector(${regconfig(fallback)}, ${text})`;
  }

  return `case ${language} ${others.map((name) => `when ${sqlString(name)} then to_tsvector(${regconfig(name)}, ${text})`).join(" ")} else to_tsvector(${regconfig(fallback)}, ${text}) end`;
}

/**
 * Two CTEs for a search that matches any term of `queryText`. `terms` holds the
 * words of the query, without the ones a configured language drops as stop
 * words. `queries` holds, per language, the tsquery that matches any term and
 * one tsquery per term, so a caller can count how many terms a row holds. A
 * query without usable terms yields no rows, so the text half finds nothing.
 */
export function relaxedQuerySql(
  languages: readonly string[],
  queryText: string,
): string {
  const kept = languages
    .map(
      (name) =>
        `\n      and length(to_tsvector(${regconfig(name)}, w.term)) > 0`,
    )
    .join("");

  const configs = languages
    .map((name) => `(${sqlString(name)}, ${regconfig(name)})`)
    .join(", ");

  return `terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(${queryText}, '')))) w(term)
    where w.term !~ '[''\\\\]'${kept}
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ${configs}) l(language, config)
    group by l.language, l.config
  )`;
}

export interface ChunkTextSql {
  /**
   * What a chunk's embedding covers: its context, a blank line and its content,
   * or the content alone. `row` is a row alias, or empty inside the table's own
   * definition.
   */
  readonly embedText: (row: string) => string;
  /** The tsvector of a chunk in its own language, over context and content. */
  readonly tsvExpression: (row: string) => string;
}

/** The text expressions of the knowledge chunks table. */
export function chunkTextSql(ctx: BlockSqlContext): ChunkTextSql {
  const languages = textSearchLanguages(ctx);
  const content = ctx.col("chunks", "content");

  const context = ctx.has("chunks", "context")
    ? ctx.col("chunks", "context")
    : undefined;

  const language = ctx.has("chunks", "language")
    ? ctx.col("chunks", "language")
    : undefined;

  const column = (row: string, name: string): string =>
    row === "" ? name : `${row}.${name}`;

  const text = (row: string, separator: string): string =>
    context === undefined
      ? column(row, content)
      : `case when ${column(row, context)} is null then ${column(row, content)} else ${column(row, context)} || ${separator} || ${column(row, content)} end`;

  return {
    embedText: (row) => text(row, String.raw`E'\n\n'`),
    tsvExpression: (row) =>
      rowTsvector(
        languages,
        language === undefined
          ? undefined
          : asText(ctx, "chunks", column(row, language)),
        text(row, "' '"),
      ),
  };
}
