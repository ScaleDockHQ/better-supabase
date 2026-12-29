import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const rendered = (
  names: readonly string[],
  modules: AnyBlocksConfig = {},
  layout: Omit<BlockSqlLayout, "modules"> = {},
): string =>
  renderBlocks([...names, "knowledge"], { ...layout, modules })
    .filter((file) => file.module === "knowledge")
    .map((file) => file.contents)
    .join("\n");

/** The body of the function `name`, up to its closing `$$`. */
const bodyOf = (sql: string, name: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${name}"(`);

  return start === -1 ? "" : sql.slice(start, sql.indexOf("$$;", start));
};

const base = ["vector-search"];

describe("knowledge priorityDirection", () => {
  it("ranks a higher priority first by default", () => {
    const sql = rendered(base);

    expect(bodyOf(sql, "knowledge_search")).toContain(
      "order by s.rank_priority desc, score desc",
    );
    expect(bodyOf(sql, "list_knowledge_collections")).toContain(
      'order by x."priority" desc',
    );
  });

  it("ranks a lower priority first with asc and puts documents without a collection last", () => {
    const sql = rendered(base, {
      knowledge: { options: { priorityDirection: "asc" } },
    });

    const search = bodyOf(sql, "knowledge_search");

    expect(search).toContain("order by s.rank_priority asc, score desc");
    expect(search).toContain("order by r.rank_priority asc, r.score desc");
    expect(search).toContain('kc."id" = x."collection_id"), 2147483647)');
    expect(bodyOf(sql, "list_knowledge_collections")).toContain(
      'order by x."priority" asc',
    );
  });

  it("refuses another order", () => {
    expect(() =>
      rendered(base, { knowledge: { options: { priorityDirection: "up" } } }),
    ).toThrow(/priorityDirection must be "asc" or "desc"/u);
  });
});

describe("knowledge index", () => {
  it("indexes the vector by default and its bits with binary", () => {
    expect(rendered(base)).toContain(
      'using hnsw ("embedding" extensions.vector_cosine_ops)',
    );

    const sql = rendered(base, {
      knowledge: { options: { index: "binary", rescore: 8 } },
    });

    expect(sql).not.toContain("vector_cosine_ops");
    expect(sql).toContain("knowledge_chunks_embedding_bit_idx");
    expect(bodyOf(sql, "knowledge_search")).toContain(
      "limit least((v_candidates) * 8, 4000)",
    );
  });

  it("measures the index the search uses against an exact search", () => {
    const sql = rendered(base, { knowledge: { options: { index: "binary" } } });

    const probe = bodyOf(sql, "probe_knowledge_recall");

    expect(probe).toContain("position('embedding_bit_idx' in v_plan::text)");
    expect(probe.split("operator(extensions.<~>)")).toHaveLength(3);
    expect(sql).not.toMatch(
      /grant execute on function "better_supabase"\."probe_knowledge_recall"[^;]*authenticated/u,
    );
  });

  it("refuses an index it doesn't know", () => {
    expect(() =>
      rendered(base, { knowledge: { options: { index: "ivfflat" } } }),
    ).toThrow('blocks.knowledge.options.index must be "full" or "binary"');
  });
});

describe("knowledge chunkIds", () => {
  it("joins the document id and idx by default", () => {
    const sql = rendered(base);

    expect(bodyOf(sql, "knowledge_search")).toContain(
      `t."document_id"::text || '#' || t."idx"::text as chunk_id`,
    );
    expect(sql).not.toContain("knowledge_chunks_id_key");
  });

  it("adds a uuid to the block's chunks and returns it with uuid", () => {
    const sql = rendered(base, {
      knowledge: { options: { chunkIds: "uuid" } },
    });

    expect(sql).toMatch(
      /alter table "better_supabase"\."knowledge_chunks" add column (if not exists )?"id" uuid not null default gen_random_uuid\(\);/u,
    );
    expect(sql).toContain("knowledge_chunks_id_key");
    expect(bodyOf(sql, "knowledge_search")).toContain(
      't."id"::text as chunk_id',
    );
  });

  it("reads the uuid column of an adopted chunks table", () => {
    const sql = rendered(
      base,
      {
        knowledge: {
          options: { chunkIds: "uuid" },
          tables: { chunks: "public.knowledge_chunks" },
          columns: {
            chunks: { id: "id", document: "file_id", index: "position" },
          },
        },
      },
      { ownTables: { "public.knowledge_chunks": "app.sql" } },
    );

    expect(sql).not.toContain("knowledge_chunks_id_key");
    expect(bodyOf(sql, "knowledge_search")).toContain(
      't."id"::text as chunk_id',
    );
  });

  it("refuses uuid when the adopted table maps the id away", () => {
    expect(() =>
      rendered(
        base,
        {
          knowledge: {
            options: { chunkIds: "uuid" },
            tables: { chunks: "public.knowledge_chunks" },
            columns: { chunks: { id: null } },
          },
        },
        { ownTables: { "public.knowledge_chunks": "app.sql" } },
      ),
    ).toThrow(/chunkIds: "uuid" needs the id column/u);
  });
});

describe("knowledge driveNodes", () => {
  it("leaves the drive node out by default", () => {
    const sql = rendered(base);

    expect(sql).not.toContain("drive_node_id");
  });

  it("adds the column, the argument and the node check with the drive block", () => {
    const sql = rendered(["drive", ...base], {
      knowledge: { options: { driveNodes: true } },
    });

    const create = bodyOf(sql, "create_knowledge_document");

    expect(sql).toMatch(
      /alter table "better_supabase"\."knowledge_documents" add column (if not exists )?"drive_node_id" uuid;/u,
    );
    expect(create).toContain("drive_node_id uuid default null");
    expect(create).toContain("KNOWLEDGE_DRIVE_NODE_NOT_FOUND");
    expect(create).toContain('"drive_node_id")');
    expect(bodyOf(sql, "get_knowledge_document")).toContain(
      "'drive_node_id', x.\"drive_node_id\"",
    );
  });

  it("stores the node without checking it when drive is not installed", () => {
    const sql = rendered(base, {
      knowledge: { options: { driveNodes: true } },
    });

    expect(bodyOf(sql, "create_knowledge_document")).not.toContain(
      "KNOWLEDGE_DRIVE_NODE_NOT_FOUND",
    );
  });
});

describe("knowledge languages", () => {
  it("indexes a chunk in its own language and falls back to textSearch", () => {
    const sql = rendered(base, {
      knowledge: {
        options: { textSearch: "english", languages: ["dutch", "german"] },
      },
    });

    expect(sql).toContain(
      `"language" text not null default 'english' constraint bsb_knowledge_chunks_language_check check ("language" in ('english', 'dutch', 'german'))`,
    );
    expect(sql).toContain(
      `generated always as (case "language" when 'dutch' then to_tsvector('dutch'::regconfig,`,
    );
    expect(sql).toContain("else to_tsvector('english'::regconfig,");
    expect(bodyOf(sql, "knowledge_search")).toContain(
      "(values ('english', 'english'::regconfig), ('dutch', 'dutch'::regconfig), ('german', 'german'::regconfig)) l(language, config)",
    );
    expect(bodyOf(sql, "write_knowledge_chunks")).toContain(
      "KNOWLEDGE_LANGUAGE",
    );
  });

  it("keeps one configuration without languages", () => {
    const sql = rendered(base);

    expect(sql).toContain(
      `"language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple'))`,
    );
    expect(sql).toContain(
      "generated always as (to_tsvector('simple'::regconfig,",
    );
  });

  it("refuses a language that is not a configuration name", () => {
    expect(() =>
      rendered(base, {
        knowledge: { options: { languages: ["english; drop"] } },
      }),
    ).toThrow(/languages/u);
  });

  it("searches an adopted chunks table without a language in the default one", () => {
    const sql = rendered(
      base,
      {
        knowledge: {
          options: { languages: ["dutch"] },
          tables: { chunks: "public.knowledge_chunks" },
          columns: {
            chunks: {
              document: "file_id",
              index: "position",
              language: null,
              context: null,
            },
          },
        },
      },
      { ownTables: { "public.knowledge_chunks": "app.sql" } },
    );

    const search = bodyOf(sql, "knowledge_search");

    expect(search).toContain("join queries q on q.language = 'simple'");
    expect(search).toContain("null::text as context");
    expect(bodyOf(sql, "pending_knowledge_chunks")).toContain(
      `'content', x."content", 'hash', md5(x."content")`,
    );
  });
});
