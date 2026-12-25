import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";

import { createQuotes } from "../../src/blocks/quotes/index.ts";
import {
  createTemplates,
  sqlTransport,
} from "../../src/blocks/templates/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = ["organizations", "outbox", "tasks", "templates"];

const LAYOUT = { modules: { tasks: { options: { templates: true } } } };

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

/** The SQLSTATE hint a statement raises, or "ok". */
async function raises(s: BlockSession, sql: string): Promise<string> {
  await s.client.query("savepoint t");

  try {
    await s.client.query(sql);
    await s.client.query("release savepoint t");

    return "ok";
  } catch (error) {
    await s.client.query("rollback to savepoint t");

    // SAFETY: pg rejects with a DatabaseError that carries the hint.
    return (error as { hint?: string }).hint ?? String(error);
  }
}

describe.skipIf(!live)("template rows", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("forks a packed starter without a stored row, instantiates it and guards the rows", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES, LAYOUT);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const tenant = await s.organization(owner, { member });
      const other = await s.organization(outsider);

      await s.client.query("reset role");
      await s.client
        .query(`create table public.bsb_clone_log (created uuid, source uuid, overrides jsonb);
        create function public.after_task_clone(new_id uuid, source uuid, overrides jsonb) returns void
        language sql security definer set search_path = '' as $$
          insert into public.bsb_clone_log values (new_id, source, overrides)
        $$;`);

      await s.service();
      const service = createTemplates({ transport: sqlTransport(s.sql) });

      expect(
        await service
          .sync([
            {
              key: "kickoff",
              type: "task",
              name: "Kickoff",
              body: { row: { title: "Kickoff call" }, children: [] },
            },
          ])
          .orThrow(),
      ).toBe(1);

      await s.asRole(owner);
      const templates = createTemplates({ transport: sqlTransport(s.sql) });

      const [starter] = await templates
        .list({ organizationId: null })
        .orThrow();

      const fork = await templates
        .fork({ source: starter!.id, organizationId: tenant })
        .orThrow();

      const { rows: forked } = await s.client.query<{
        id: string;
        title: string;
      }>("select id, title from better_supabase.tasks where template_id = $1", [
        fork.id,
      ]);

      expect(forked).toMatchObject([{ title: "Kickoff call" }]);

      const packed = await templates.pack(fork.id).orThrow();

      expect(packed).toMatchObject({ version: 2, publishedAt: undefined });

      await s.as(owner);

      const { rows: applied } = await s.client.query<{ id: string }>(
        "select (better_supabase.instantiate_template($1, $2) ->> 'subjectId') as id",
        [fork.id, tenant],
      );

      await s.client.query("reset role");

      const { rows: log } = await s.client.query<{
        created: string;
        source: string;
      }>("select created, source from public.bsb_clone_log");

      expect(log).toEqual([{ created: applied[0]!.id, source: forked[0]!.id }]);

      await s.as(outsider);

      expect(
        await raises(
          s,
          `select better_supabase.instantiate_template('${fork.id}', '${other}')`,
        ),
      ).toBe("TEMPLATE_NOT_FOUND");
      expect(
        await raises(
          s,
          `select better_supabase.unpack_template('${fork.id}', gen_random_uuid(), '${tenant}')`,
        ),
      ).toBe("TEMPLATE_FORBIDDEN");

      await s.asRole(member);

      expect(await templates.pack(fork.id).then(hint)).toBe(
        "TEMPLATE_FORBIDDEN",
      );

      await s.asRole(member);

      const seen = await s.client.query(
        "select 1 from better_supabase.tasks where id = $1",
        [forked[0]!.id],
      );

      expect(seen.rowCount).toBe(1);

      await s.client.query("reset role");

      const { rows: policies } = await s.client.query<{ policyname: string }>(
        "select policyname from pg_policies where schemaname = 'better_supabase' and tablename = 'tasks' and permissive = 'RESTRICTIVE' and policyname like '%template%' order by 1",
      );

      expect(policies.map((row) => row.policyname)).toEqual([
        expect.stringMatching(/tasks_template_delete$/),
        expect.stringMatching(/tasks_template_insert$/),
        expect.stringMatching(/tasks_template_read$/),
        expect.stringMatching(/tasks_template_update$/),
      ]);
    } finally {
      await s.close();
    }
  });

  it("updates a template quote, which has no number", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(
        "alter table better_supabase.quotes add column if not exists template_id uuid, add column if not exists source_template_id uuid, alter column number drop not null, alter column identifier drop not null",
      );
      await s.install(["organizations", "outbox", "templates", "quotes"], {
        modules: { quotes: { options: { templates: true } } },
      });

      const owner = await s.user("quote-owner");
      const tenant = await s.organization(owner);

      await s.client.query("reset role");

      const [template] = await s.rows<{ id: string }>(
        "insert into better_supabase.templates (tenant_id, type, name) values ($1, 'quote', 'Rollout') returning id",
        [tenant],
      );

      await s.as(owner);

      const created = await s.value<{ id: string; number: string | null }>(
        "better_supabase.create_quote($1, $2::jsonb, '[]'::jsonb)",
        [
          tenant,
          JSON.stringify({ title: "Rollout", templateId: template!.id }),
        ],
      );

      expect(created.number).toBeNull();

      await s.asRole(owner);

      const quotes = createQuotes({ transport: sqlTransport(s.sql), tenant });

      const updated = await quotes
        .update({ quoteId: created.id, input: { title: "Renamed" } })
        .orThrow();

      expect(updated.title).toBe("Renamed");
      expect(updated.number).toBeUndefined();
      expect(updated.identifier).toBeUndefined();

      const page = await quotes.page().orThrow();

      expect(page.items.map((quote) => quote.id)).toEqual([created.id]);
    } finally {
      await s.close();
    }
  });
});
