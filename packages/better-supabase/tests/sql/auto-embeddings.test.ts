import { describe, expect, it } from "vitest";

import { renderAutoEmbedding } from "../../src/sql/auto-embeddings.ts";

describe("renderAutoEmbedding", () => {
  it("renders the column, index, triggers, drain and cron job", () => {
    const sql = renderAutoEmbedding({
      table: "articles",
      content: ["title", "body"],
      dimensions: 1536,
    });

    expect(sql).toContain(
      'add column if not exists "embedding" "extensions".halfvec(1536)',
    );
    expect(sql).toContain("using hnsw");
    expect(sql).toContain('"extensions".halfvec_cosine_ops');
    expect(sql).toContain("select pgmq.create('articles_embed')");
    expect(sql).toContain("\nselect cron.schedule('articles_embeddings'");
    expect(sql).not.toContain("perform cron.schedule");
    expect(sql).toContain("vault.decrypted_secrets");
    expect(sql).toContain('"articles_apply_embedding"');
  });

  it("sends with http_post after checking pg_net's backlog", () => {
    const base = { table: "articles", content: ["body"], dimensions: 8 };
    const sql = renderAutoEmbedding(base);

    expect(sql).toContain(
      "create or replace function better_supabase.http_post(",
    );
    expect(sql).toContain("better_supabase.http_capacity(10) < 1");
    expect(sql).toContain("perform better_supabase.http_post(");
    expect(sql).toContain("timeout_ms := 5000,");
    expect(sql).toContain("skip_on_reject := true");
    expect(sql).not.toContain("perform net.http_post");
    expect(renderAutoEmbedding({ ...base, httpHelper: false })).not.toContain(
      "create or replace function better_supabase.http_post(",
    );
  });

  it("rejects bad names and sizes", () => {
    const base = { table: "a", content: ["t"], dimensions: 8 };

    expect(() => renderAutoEmbedding({ ...base, table: "a;drop" })).toThrow(
      /table/,
    );
    expect(() => renderAutoEmbedding({ ...base, content: [] })).toThrow(
      /content/,
    );
    expect(() =>
      renderAutoEmbedding({ ...base, dimensions: 2001, type: "vector" }),
    ).toThrow(/dimensions/);
    expect(() => renderAutoEmbedding({ ...base, schedule: "x'; --" })).toThrow(
      /schedule/,
    );
  });
});
