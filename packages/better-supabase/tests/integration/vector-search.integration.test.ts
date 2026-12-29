import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const TABLE = "bsb_small_tenant";
const SIZE = 1536;

/** A vector along the axis `first`, with a little of the axis `second`. */
const vector = (first: string, second = "0"): string =>
  `(select array_agg(case d when ${first} then 1 when ${second} then 0.1 else 0 end order by d) from generate_series(1, ${String(SIZE)}) d)::extensions.vector`;

describe.skipIf(!live)("vector search over a shared table", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("finds every row of a small tenant that lies far from the query", async () => {
    const s = await BlockSession.open(pool);

    const count = async (from: string): Promise<number | undefined> => {
      const { rows } = await s.client.query<{ count: number }>(
        `select count(*)::integer as count from ${from}`,
      );

      return rows[0]?.count;
    };

    try {
      await s.client.query(`
        create table public.${TABLE} (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, embedding extensions.vector(${String(SIZE)}));
        create index on public.${TABLE} using hnsw (embedding extensions.vector_cosine_ops);
      `);
      await s.install(
        [
          "organizations",
          "ai-chat",
          "ai-files",
          "knowledge",
          "memory",
          "vector-search",
        ],
        {
          vectorSearch: [
            { table: TABLE, column: "embedding", distance: "cosine" },
          ],
        },
      );
      const mine = await s.user("small");
      const other = await s.user("large");
      const tenant = await s.organization(mine, {});
      const large = await s.organization(other, {});

      // The large tenant's rows lie on the query and hide the small tenant's.
      await s.client.query(`
        insert into public.${TABLE} (tenant_id, embedding)
        select '${large}', ${vector("1", "2 + (i % 500)")} from generate_series(1, 2000) i;
        insert into public.${TABLE} (tenant_id, embedding)
        select '${tenant}', ${vector("1000 + i")} from generate_series(1, 5) i;
        alter table public.${TABLE} enable row level security;
        create policy "own organization" on public.${TABLE} for select to authenticated
          using (tenant_id = any (array(select better_supabase.member_organization_ids())));
        grant select on public.${TABLE} to authenticated;

        insert into better_supabase.memories (tenant_id, scope, kind, content, embedding, embedding_model)
        select tenant_id, 'organization', 'archival', 'fact', embedding, 'test' from public.${TABLE};

        insert into better_supabase.ai_chats (id, tenant_id, owner_id)
        select id, tenant_id, case tenant_id when '${tenant}' then '${mine.id}'::uuid else '${other.id}' end from public.${TABLE};
        insert into better_supabase.memory_message_embeddings (chat_id, message_id, user_id, tenant_id, embedding, embedding_model)
        select c.id, 'm', c.owner_id, c.tenant_id, r.embedding, 'test'
        from public.${TABLE} r join better_supabase.ai_chats c on c.id = r.id;

        with documents as (
          insert into better_supabase.knowledge_documents (tenant_id, scope, title, status, chunk_count, embedding_model)
          select tenant_id, 'organization', 'Handbook', 'ready', count(*), 'test' from public.${TABLE} group by tenant_id
          returning id, tenant_id
        )
        insert into better_supabase.knowledge_chunks (document_id, idx, content, embedding, embedding_model)
        select d.id, row_number() over (partition by d.id), 'text', r.embedding, 'test'
        from public.${TABLE} r join documents d on d.tenant_id = r.tenant_id;

        -- What a planner with wrong statistics picks, with a scan that gives up
        -- as early as one over a much larger table does.
        set local enable_seqscan = off;
        set local enable_bitmapscan = off;
        set local enable_sort = off;
        set local hnsw.max_scan_tuples = 1;
      `);
      await s.asRole(mine);

      const query = vector("1");

      expect({
        rows: await count(`public.search_${TABLE}(${query}, 5)`),
        scores: await count(`public.search_${TABLE}_scores(${query}, 5)`),
        knowledge: await count(
          `jsonb_array_elements(better_supabase.knowledge_search('${tenant}', ${query}, k => 5, model => 'test', audiences => '{internal}'))`,
        ),
        memories: await count(
          `jsonb_array_elements(better_supabase.memory_search('${tenant}', ${query}, ns => '{"scope":"organization"}', k => 5, model => 'test'))`,
        ),
        messages: await count(
          `jsonb_array_elements(better_supabase.recall_ai_messages('${tenant}', ${query}, 'test', 5))`,
        ),
      }).toEqual({
        rows: 5,
        scores: 5,
        knowledge: 5,
        memories: 5,
        messages: 5,
      });
    } finally {
      await s.close();
    }
  });
});
