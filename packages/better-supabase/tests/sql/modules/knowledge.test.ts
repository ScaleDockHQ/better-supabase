import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleContext } from "../../../src/sql/module-context.ts";
import { knowledgeSearchUpgradeSql } from "../../../src/sql/modules/knowledge-upgrades.ts";
import { SQL_MODULES } from "../../../src/sql/registry.ts";
import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("knowledge", { modules })!;

const rendered = (names: readonly string[], modules: AnyBlocksConfig = {}) =>
  renderBlocks([...names, "knowledge"], { modules })
    .filter((file) => file.module === "knowledge")
    .map((file) => file.contents)
    .join("\n");

describe("knowledge module", () => {
  it("owns the document and chunk tables with an hnsw and a gin index", () => {
    const sql = body();

    expect(sql).toContain(
      'create table "better_supabase"."knowledge_documents" (',
    );
    expect(sql).toContain(
      'create table "better_supabase"."knowledge_chunks" (',
    );
    expect(sql).toContain('"embedding" extensions.vector(1536)');
    expect(sql).toContain("using hnsw");
    expect(sql).toContain("extensions.vector_cosine_ops");
    expect(sql).toContain("using gin");
    expect(sql).toContain("to_tsvector('simple'::regconfig");
  });

  it("takes halfvec, more dimensions and another text search config", () => {
    const sql = body({
      knowledge: {
        options: { type: "halfvec", dimensions: 3072, textSearch: "english" },
      },
    });

    expect(sql).toContain('"embedding" extensions.halfvec(3072)');
    expect(sql).toContain("extensions.halfvec_cosine_ops");
    expect(sql).toContain("to_tsvector('english'::regconfig");
  });

  it("rejects a bad type, dimension count, config or queue", () => {
    const options = (value: Record<string, unknown>) => () =>
      moduleBody("knowledge", { modules: { knowledge: { options: value } } });

    expect(options({ type: "sparsevec" })).toThrow(/type/);
    expect(options({ dimensions: 3072 })).toThrow(/dimensions/);
    expect(options({ dimensions: 0 })).toThrow(/dimensions/);
    expect(options({ type: "halfvec", dimensions: 5000 })).toThrow(
      /dimensions/,
    );
    expect(options({ textSearch: "english; drop" })).toThrow(/textSearch/);
    expect(options({ embedQueue: "Bad-Queue" })).toThrow(/embedQueue/);
  });

  it("fuses vector and text ranks in an invoker search", () => {
    const sql = body();

    const search = sql.slice(
      sql.indexOf('function "better_supabase"."knowledge_search"'),
    );

    expect(search).toContain("security invoker");
    expect(search).toContain("1.0 / (60 + ");
    expect(search).toContain("'relaxed_order'");
    expect(search).toContain("priority_order boolean default true");
    expect(search).toContain("'chunk_id'");
    expect(search).toContain("'organization_id'");
  });

  it("pins query and stored embeddings to their model", () => {
    const sql = body();

    const search = sql.slice(
      sql.indexOf('function "better_supabase"."knowledge_search"'),
    );

    expect(search).toContain("ef_search integer default null,");
    expect(search).toContain("KNOWLEDGE_MODEL_REQUIRED");
    expect(search).toMatch(
      /t\."document_id" in \(select x\."id" from \S+ x where .+ and x\."embedding_model" = knowledge_search\.model\)/s,
    );
    expect(sql).toContain("KNOWLEDGE_MODEL_MISMATCH");
  });

  it("reads only the collections of the audiences a search names", () => {
    const sql = body();

    const search = sql.slice(
      sql.indexOf(
        'create or replace function "better_supabase"."knowledge_search"',
      ),
    );

    expect(search).toContain("audiences text[] default null");
    expect(search).toContain("KNOWLEDGE_AUDIENCE_REQUIRED");
    expect(search).toContain(
      `(x."collection_id" is null and 'internal' = any(knowledge_search.audiences))`,
    );
    expect(search).toContain(
      `kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)`,
    );
    // The vector half filters documents itself, so it names the audience too.
    expect(search.split("= any(knowledge_search.audiences)")).toHaveLength(5);
    expect(sql).toContain(
      `"audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$')`,
    );
    expect(sql).toContain("KNOWLEDGE_AUDIENCE");
  });

  it("matches any term, and half of them next to a query embedding", () => {
    const search = body().slice(
      body().indexOf(
        'create or replace function "better_supabase"."knowledge_search"',
      ),
    );

    expect(search).not.toContain("websearch_to_tsquery");
    expect(search).toContain("string_agg('''' || terms.term || '''', ' | ')");
    expect(search).toContain(
      "knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries)",
    );
    expect(search).toContain('ts_rank_cd(t."tsv", q.query, 1)');
  });

  it("returns the similarity, drops hits under the floor and adds neighbours", () => {
    const search = body().slice(
      body().indexOf(
        'create or replace function "better_supabase"."knowledge_search"',
      ),
    );

    expect(search).toContain("min_similarity double precision default null");
    expect(search).toContain("neighbours integer default 0");
    expect(search).toContain("text_weight double precision default null");
    expect(search).toContain("'similarity', r.similarity");
    expect(search).toContain(
      "s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)",
    );
    expect(search).toContain(
      "between r.idx - v_neighbours and r.idx + v_neighbours",
    );
    expect(search).toContain(
      "coalesce(s.similarity, 0) + v_text_weight * s.coverage",
    );
    expect(search).toContain(
      "knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null",
    );
  });

  it("covers a chunk's context in its index and its embedding", () => {
    const sql = body();

    expect(sql).toContain(
      `case when "context" is null then "content" else "context" || ' ' || "content" end`,
    );
    expect(sql).toContain(
      String.raw`md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)`,
    );
    expect(sql).toContain(
      String.raw`md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end)`,
    );
  });

  it("upgrades version 10 in place", () => {
    const ctx = moduleContext("knowledge", {}, ["vector-search", "knowledge"]);
    const step = knowledgeSearchUpgradeSql(ctx);

    expect(SQL_MODULES["knowledge"]?.version).toBe(11);
    expect(
      SQL_MODULES["knowledge"]?.upgrades
        ?.find((item) => item.from === 10)
        ?.sql(ctx),
    ).toBe(step);

    expect(step).toContain(
      `alter table "better_supabase"."knowledge_collections" add column if not exists "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check`,
    );
    expect(step).toContain(
      `alter table "better_supabase"."knowledge_chunks" drop column if exists "tsv";`,
    );
    expect(step).toContain(
      `add column "tsv" tsvector generated always as (to_tsvector('simple'::regconfig,`,
    );
    expect(step).toContain("knowledge_chunks_tsv_idx");
  });

  it("keeps an embedding only while the content and model stay the same", () => {
    const sql = body();

    expect(sql).toContain("md5(");
    expect(sql).toContain("v_keep");
  });

  it("enqueues an embed job only with jobs installed", () => {
    expect(body()).not.toContain("enqueue_job");

    const withJobs = rendered(["queue"], { queue: {} });

    expect(withJobs).toContain(
      `"better_supabase"."enqueue_job"(queue => 'knowledge_embed'`,
    );

    const renamed = rendered(["queue"], {
      queue: {},
      knowledge: { options: { embedQueue: "embed" } },
    });

    expect(renamed).toContain(
      `"better_supabase"."enqueue_job"(queue => 'embed'`,
    );
  });

  it("links documents to files and chats only when those are installed", () => {
    expect(body()).not.toContain('"better_supabase"."ai_files"');
    expect(body()).not.toContain("ai_chat_can_read");

    const both = rendered(["ai-chat", "ai-files"], {
      "ai-chat": {},
      "ai-files": {},
    });

    expect(both).toContain('references "better_supabase"."ai_files"');
    expect(both).toContain('"better_supabase"."ai_chat_can_read"(');
  });

  it("keeps service functions to the service role", () => {
    const sql = body();

    for (const name of [
      "pending_knowledge_chunks",
      "set_knowledge_embeddings",
      "fail_knowledge_document",
      "pending_knowledge_documents",
      "reembed_knowledge",
      "count_knowledge_embedded_by_model",
      "invalidate_knowledge_embeddings",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"."${name}"\\([^)]*\\) from public, anon, authenticated;`,
        ),
      );
    }
  });

  it("queues a file's ingestion with ai-files and jobs", () => {
    expect(rendered(["ai-files"], { "ai-files": {} })).not.toContain(
      '"better_supabase"."queue_knowledge_file"(',
    );

    const sql = rendered(["ai-files", "queue"], { "ai-files": {}, queue: {} });

    expect(sql).toContain('"better_supabase"."queue_knowledge_file"(');
    expect(sql).toContain(
      `"better_supabase"."enqueue_job"(queue => 'knowledge_ingest'`,
    );
  });

  it("groups documents into collections with a visibility and grants", () => {
    const sql = body();

    expect(sql).toContain(
      'create table "better_supabase"."knowledge_collections" (',
    );
    expect(sql).toContain(
      'create table "better_supabase"."knowledge_collection_grants" (',
    );
    expect(sql).toContain("('automatic', 'restricted', 'disabled')");
    expect(sql).toContain('"collection_id" uuid');
    expect(sql).toContain('"knowledge_collection_readable"("id")');
    expect(sql).toContain("hint = 'KNOWLEDGE_VISIBILITY'");
    expect(sql).toContain("hint = 'KNOWLEDGE_GRANT'");
    expect(sql).toContain(
      '"set_knowledge_collection_grant"(uuid, uuid, text, boolean)',
    );
    expect(sql).not.toContain('"team_members"');
  });

  it("checks team grants against team members with teams installed", () => {
    const sql = rendered(["teams"]);

    expect(sql).toContain('"better_supabase"."team_members" tm');
  });

  it("keeps system documents tenant-free and shared with every tenant", () => {
    const sql = body();

    expect(sql).toContain("knowledge_documents_system_check");
    expect(sql).toContain('"tenant_id" is null');
    expect(sql).toContain("collections uuid[] default null");
    expect(sql).toContain("<> 'disabled'");
    expect(sql).toContain('"priority"');
  });

  it("scopes knowledge to a record that the reader can read with subjects", () => {
    expect(body()).not.toContain("knowledge_subject_readable");
    expect(body()).toContain("knowledge_documents_subject_check");
    expect(body()).toContain("then false else (");

    const sql = rendered(["subjects"], { subjects: {} });

    const subjectsConfig = renderBlocks(["subjects", "knowledge"], {
      modules: { subjects: {} },
      subjects: {
        ticket: {
          table: "public.tickets",
          idType: "uuid",
          permissions: { read: "tickets.read" },
        },
      },
    })
      .filter((file) => file.module === "knowledge")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).not.toContain("knowledge_subject_readable");
    expect(subjectsConfig).toContain(
      'create or replace function "better_supabase"."knowledge_subject_readable"(subject_type text, subject_id text)',
    );
    expect(subjectsConfig).toContain(
      `"better_supabase"."can_subject"(knowledge_subject_readable.subject_type, knowledge_subject_readable.subject_id, 'read')`,
    );
    expect(subjectsConfig).toContain(
      `case when "scope" = 'subject' then case "better_supabase"."knowledge_documents"."subject_type"`,
    );
    expect(subjectsConfig).toContain(
      `when 'ticket' then exists (select 1 from "public"."tickets" s where s."id" = ("better_supabase"."knowledge_documents"."subject_id")::uuid`,
    );
    expect(subjectsConfig).toContain(
      `else coalesce("better_supabase"."can_subject"("better_supabase"."knowledge_documents"."subject_type", "better_supabase"."knowledge_documents"."subject_id", 'read'), false)`,
    );
    expect(subjectsConfig).toContain("'user', 'subject')");
    expect(subjectsConfig).toContain("hint = 'KNOWLEDGE_DOCUMENT_INVALID'");
    expect(subjectsConfig).toContain(
      "hint = 'KNOWLEDGE_DOCUMENT_SUBJECT_NOT_FOUND'",
    );
    expect(subjectsConfig).toContain(`from "public"."tickets" s where`);
    expect(subjectsConfig).toContain(
      "subject_type text default null,\n  subject_id text default null\n)",
    );
  });

  it("types team grants with the teams id type and keeps the tenant", () => {
    const sql = rendered(["teams"]);

    expect(sql).toContain('"team_id" uuid,');
    expect(sql).toContain('tm."team_id" = x."team_id"');
    expect(sql).toContain(
      '"set_knowledge_collection_grant"(uuid, uuid, uuid, boolean)',
    );
    expect(sql).toContain('"tenant_id" uuid');
    expect(sql).toContain('values (v_row."id", v_row."tenant_id",');

    const bigint = rendered(["teams"], {
      teams: { options: { teamIdType: "bigint" } },
    });

    expect(bigint).toContain('"team_id" bigint,');
  });

  it("tracks chunk embedding_model and supports mapped stale invalidation", () => {
    const sql = body();

    expect(sql).toContain('"embedding_model" text,');
    expect(sql).toContain('and t."embedding_model" = knowledge_search.model');
    expect(sql).toContain('"count_knowledge_embedded_by_model"');
    expect(sql).toContain('"invalidate_knowledge_embeddings"');

    expect(() =>
      rendered([], { knowledge: { options: { invalidateStatus: "stale" } } }),
    ).toThrow(/mapped documents table/);

    const mapped = renderBlocks(["knowledge", "queue"], {
      ownTables: {
        "public.knowledge_files": "supabase/schemas/knowledge.sql",
        "public.knowledge_chunks": "supabase/schemas/knowledge.sql",
      },
      ownColumns: {
        "public.knowledge_files": [
          "id",
          "organization_id",
          "created_by",
          "scope",
          "scope_id",
          "title",
          "metadata",
          "status",
          "embedding_model",
          "updated_at",
        ],
        "public.knowledge_chunks": [
          "file_id",
          "chunk_index",
          "content",
          "embedding",
        ],
      },
      modules: {
        queue: {},
        knowledge: {
          tables: {
            documents: "public.knowledge_files",
            chunks: "public.knowledge_chunks",
          },
          columns: {
            documents: {
              id: "id",
              tenant: "organization_id",
              owner: "created_by",
              scope: "scope",
              scopeId: "scope_id",
              title: "title",
              metadata: "metadata",
              status: "status",
              model: "embedding_model",
              updatedAt: "updated_at",
            },
            chunks: {
              document: "file_id",
              index: "chunk_index",
              content: "content",
              embedding: "embedding",
            },
          },
          options: {
            invalidateStatus: "stale",
            invalidateMetadataFlag: "platformReembed",
          },
        },
      },
    })
      .filter((file) => file.module === "knowledge")
      .map((file) => file.contents)
      .join("\n");

    // Mapped chunks without a model column fall back to document-only filtering.
    expect(mapped).not.toContain(
      'and t."embedding_model" = knowledge_search.model',
    );
    expect(mapped).toContain(`as_column_type('stale'`);
    expect(mapped).toContain(`jsonb_build_object('platformReembed', true)`);

    // Stale invalidation does not enqueue on the embed queue.
    const invalidateBody = mapped.slice(
      mapped.indexOf('"invalidate_knowledge_embeddings"'),
    );

    expect(invalidateBody).not.toContain("enqueue_job");
  });
});
