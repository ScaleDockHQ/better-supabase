import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const subjects: BlockSqlLayout["subjects"] = {
  task: {
    table: "app.tasks",
    title: "name",
    url: "/tasks/{id}?board={board_id}",
    deletedAt: "deleted_at",
    search: { body: ["description", "notes"] },
  },
  doc: { table: "app.docs", search: { title: "heading" } },
  label: { table: "app.labels", title: "name", tenant: false, search: {} },
  plain: { table: "app.plain", title: "name" },
};

const render = (
  layout: BlockSqlLayout,
  names: readonly string[] = ["search"],
) => renderBlocks(names, layout).filter((file) => file.module === "search");

const sqlOf = (layout?: BlockSqlLayout, names?: readonly string[]) =>
  render(layout ?? { subjects }, names)
    .map((file) => file.contents)
    .join("\n");

describe("search module", () => {
  it("indexes each searched subject through a trigger on its columns", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `after update of "id", "organization_id", "name", "description", "notes", "deleted_at", "board_id" on "app"."tasks"`,
    );
    expect(sql).toContain(
      `execute function "better_supabase"."search_index_row"('task', 'id')`,
    );
    expect(sql).toContain(`create trigger "bsb_search_doc_index"`);
    expect(sql).not.toContain("bsb_search_label_index");
    expect(sql).not.toContain("bsb_search_plain_index");
    expect(sql).toContain(
      `nullif(concat_ws(E'\\n', s."description"::text, s."notes"::text), '')`,
    );
    expect(sql).toContain(`and s."deleted_at" is null;`);
    expect(sql).toContain("'/tasks/' ||");
    expect(sql).toContain(
      `select s."organization_id", s."heading"::text, null, null`,
    );
  });

  it("indexes a subject with search.statement through statement triggers", () => {
    const sql = sqlOf({
      subjects: {
        task: {
          table: "app.tasks",
          title: "name",
          url: "/tasks/{id}?board={board_id}",
          deletedAt: "deleted_at",
          search: { statement: true },
        },
      },
    });

    expect(sql).not.toContain(`create trigger "bsb_search_task_index"`);
    expect(sql).toContain(
      `after insert on "app"."tasks" referencing new table as new_rows`,
    );
    expect(sql).toContain(
      `after update on "app"."tasks" referencing old table as old_rows new table as new_rows`,
    );
    expect(sql).toContain(
      `"better_supabase"."search_index_stmt"('task', 'id', 'id,organization_id,name,deleted_at,board_id')`,
    );
    expect(sql).toContain(
      `after delete on "app"."tasks" referencing old table as old_rows`,
    );
  });

  it("leaves the index trigger on a later block's table to that block's file", () => {
    const files = renderBlocks(["search", "tasks"], {
      subjects: {
        ...subjects,
        work_item: {
          table: "better_supabase.tasks",
          title: "title",
          search: {},
        },
      },
    });

    const contents = (module: string) =>
      files
        .filter((file) => file.module === module)
        .map((file) => file.contents)
        .join("\n");

    expect(contents("search")).not.toContain("bsb_search_work_item_index");
    expect(contents("tasks")).toContain(
      `create trigger "bsb_search_work_item_index"`,
    );
  });

  it("searches as the caller with websearch, prefixes and trigrams", () => {
    const sql = sqlOf();

    expect(sql).toContain("security invoker");
    expect(sql).toContain("websearch_to_tsquery('simple', v_norm)");
    expect(sql).toContain("quote_literal(w) || ':*'");
    expect(sql).toContain("operator(extensions.%) v_norm");
    expect(sql).toContain(`"better_supabase"."can_subjects"(`);
    expect(sql).toContain("better_supabase.tenant_ids_with('search.read')");
    expect(sql).not.toContain("vector_hits");
  });

  it("reads recents and favorites from share-links when it is installed", () => {
    expect(sqlOf()).toContain(
      "select null::text, null::text, null::timestamptz, null::timestamptz where false",
    );

    const sql = sqlOf({ subjects }, ["share-links", "search"]);

    expect(sql).toContain(`from "better_supabase"."subject_user_state" s`);
    expect(sql).toContain(
      `insert into "better_supabase"."subject_user_state" as st`,
    );
  });

  it("keeps embeddings and fuses ranks with vector-search and dimensions", () => {
    const sql = sqlOf(
      {
        subjects,
        modules: {
          search: { options: { dimensions: 384, config: "english" } },
        },
      },
      ["vector-search", "search"],
    );

    expect(sql).toContain(
      `alter table "better_supabase"."search_documents" add column "embedding" "extensions".vector(384);`,
    );
    expect(sql).toContain("vector_hits as materialized");
    expect(sql).toContain("coalesce(1.0 / (60 + t.rank), 0)");
    expect(sql).toContain("search_set_embedding");
    expect(sql).toContain(
      `search_set_embeddings"(subject_types text[], subject_ids text[], content_hashes text[], embeddings text[])`,
    );
    expect(sql).toContain(
      "from unnest(subject_types, subject_ids, content_hashes, embeddings)",
    );
    expect(sql).toContain("SEARCH_EMBEDDINGS_TOO_LARGE");
    expect(sql).toContain(
      `create index search_documents_pending_idx on "better_supabase"."search_documents" ("updated_at") where "embedding" is null;`,
    );
    expect(sql).toContain("to_tsvector('english'");
    expect(sql).toContain(
      `"embedding" = case when "better_supabase"."search_documents"."content_hash" = excluded."content_hash"`,
    );
    expect(
      sqlOf({
        subjects,
        modules: { search: { options: { dimensions: 384 } } },
      }),
    ).not.toContain("vector_hits");
    expect(sqlOf()).not.toContain("search_documents_pending_idx");
  });

  it("indexes facets and a sort key, and pages with search_page", () => {
    const sql = sqlOf({
      subjects: {
        task: {
          table: "app.tasks",
          title: "name",
          search: { facets: ["customer_id", "status"] },
        },
      },
    });

    expect(sql).toContain(
      `jsonb_strip_nulls(jsonb_build_object('customer_id', s."customer_id", 'status', s."status"))`,
    );
    expect(sql).toContain(
      `after update of "id", "organization_id", "name", "customer_id", "status" on "app"."tasks"`,
    );
    expect(sql).toContain(`using gin ("facets" jsonb_path_ops)`);
    expect(sql).toContain(
      `search_documents_browse_idx on "better_supabase"."search_documents" ("tenant_id", "subject_type", "sort_key", "subject_id")`,
    );
    expect(sql).toContain(
      `search_documents_browse_all_idx on "better_supabase"."search_documents" ("tenant_id", "sort_key", "subject_id", "subject_type")`,
    );
    expect(sql).not.toContain("search_documents_tenant_idx on");
    expect(sql).toContain(
      `v_title_norm := "better_supabase"."search_normalize"(v_title);`,
    );
    expect(sql).toContain(`left(v_title_norm, 200)`);
    expect(sql).toContain(`"better_supabase"."search_page"(q text`);
    expect(sql).toContain("limit 500");
    expect(sql).toContain(`d."facets" @> v_filter`);
    expect(sql).toMatch(/search_page[^]*security invoker/);
  });

  it("reindexes in the data file, only when a subject is searched", () => {
    const data = (layout: BlockSqlLayout) =>
      render(layout)
        .filter((file) => file.kind === "data")
        .map((file) => file.contents)
        .join("");

    expect(data({ subjects })).toContain(
      `select "better_supabase"."search_reindex"();`,
    );
    expect(data({})).not.toContain("search_reindex");
  });

  it("rejects a bad config or dimensions", () => {
    expect(() =>
      sqlOf({
        subjects,
        modules: { search: { options: { config: "en glish" } } },
      }),
    ).toThrow("options.config must be a text search configuration");
    expect(() =>
      sqlOf({
        subjects,
        modules: { search: { options: { dimensions: 1.5 } } },
      }),
    ).toThrow("options.dimensions must be the embedding size");
  });

  it("renders nothing in custom mode, and no table over the app's index", () => {
    expect(
      sqlOf({ subjects, modules: { search: { mode: "custom" } } }),
    ).not.toContain("search_refresh");

    const appIndex = sqlOf({
      subjects,
      modules: { search: { tables: { documents: "app.search_index" } } },
      ownTables: { "app.search_index": "app.sql" },
    });

    expect(appIndex).not.toContain('"better_supabase"."search_documents"');
    expect(appIndex).not.toContain(
      'create table if not exists "app"."search_index"',
    );
    expect(appIndex).toContain(`from "app"."search_index" d`);
  });

  it("ranks only the rows the full-text index matched (EX-1504)", () => {
    const sql = sqlOf();

    const start = sql.indexOf(
      'create or replace function "better_supabase"."search"(',
    );

    const body = sql.slice(start, sql.indexOf("$$;", start));

    expect(body).toMatch(
      /case when d\."tsv" @@ v_web or \(v_prefix is not null and d\."tsv" @@ v_prefix\)\s+then 2 \* coalesce\(ts_rank_cd/u,
    );
    expect(body).toContain('extensions.similarity(d."title_search", v_norm)');
  });
});
