import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { AUDIENCE_PATTERN, DEFAULT_AUDIENCE } from "./knowledge-collections.ts";
import { chunkTextSql, textSearchLanguages } from "./knowledge-text-search.ts";

/**
 * Version 10 to 11: the audience of a collection, and the context and language
 * of a chunk. A generated column can't change its expression in place on every
 * supported Postgres, so the upgrade drops `tsv` and adds it again; that
 * rewrites the chunks table once and keeps every embedding.
 */
export function knowledgeSearchUpgradeSql(ctx: BlockSqlContext): string {
  const statements: string[] = [];

  if (ctx.owns("collections")) {
    const audience = ctx.col("collections", "audience");
    const { name } = ctx.tableName("collections");

    statements.push(
      `alter table ${ctx.table("collections")} add column if not exists ${audience} text not null default ${sqlString(DEFAULT_AUDIENCE)} constraint bsb_${name}_audience_check check (${audience} ~ ${sqlString(AUDIENCE_PATTERN)});`,
    );
  }

  if (ctx.owns("chunks")) {
    const chunks = ctx.table("chunks");
    const context = ctx.col("chunks", "context");
    const language = ctx.col("chunks", "language");
    const tsv = ctx.col("chunks", "tsv");
    const { name } = ctx.tableName("chunks");
    const languages = textSearchLanguages(ctx);
    const list = languages.map((name) => sqlString(name)).join(", ");

    statements.push(
      `alter table ${chunks} add column if not exists ${context} text constraint bsb_${name}_context_check check (length(${context}) <= 4000);`,
      `alter table ${chunks} add column if not exists ${language} text not null default ${sqlString(languages[0] ?? "simple")} constraint bsb_${name}_language_check check (${language} in (${list}));`,
      `alter table ${chunks} drop column if exists ${tsv};`,
      `alter table ${chunks} add column ${tsv} tsvector generated always as (${chunkTextSql(ctx).tsvExpression("")}) stored;`,
      `create index if not exists knowledge_chunks_tsv_idx on ${chunks} using gin (${tsv});`,
    );
  }

  return statements.join("\n");
}
