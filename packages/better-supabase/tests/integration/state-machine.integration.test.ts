import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createApprovals } from "../../src/blocks/approvals/index.ts";
import { createStateMachine } from "../../src/blocks/state-machine/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

// role_in reads memberships, which the organizations module creates after this runs.
const TABLES = `set local check_function_bodies = off;
create schema sm_it;
create table sm_it.quotes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  status text
);
create function sm_it.role_in(org uuid) returns text
language sql stable security definer set search_path = '' as $$
  select m.role from better_supabase.memberships m
  where m.organization_id = org and m.user_id = auth.uid()
$$;
grant execute on function sm_it.role_in(uuid) to authenticated;
alter table sm_it.quotes enable row level security;
create policy quotes_read on sm_it.quotes for select to authenticated
  using (sm_it.role_in(organization_id) is not null);
create policy quotes_update on sm_it.quotes for update to authenticated
  using (sm_it.role_in(organization_id) in ('owner', 'admin', 'member'));
grant usage on schema sm_it to authenticated;
grant select, update on sm_it.quotes to authenticated;`;

const MODULES = [
  "organizations",
  "outbox",
  "notifications",
  "state-machine",
  "approvals",
];

const layout = (owner: string): BlockSqlLayout => ({
  subjects: { quote: { table: "sm_it.quotes", idType: "uuid" } },
  modules: {
    "state-machine": {
      options: {
        machines: {
          quote: {
            column: "status",
            initial: "draft",
            stages: true,
            lifecycle: true,
            version: 2,
            order: ["draft", "sent", "accepted"],
            flags: ["urgent"],
            transitions: { draft: ["sent", "void"], sent: ["accepted"] },
            requiresApproval: { sent: ["accepted"] },
          },
        },
      },
    },
    approvals: {
      options: {
        policies: {
          quote: {
            accept: {
              steps: [{ approvers: { users: [owner] } }],
              run: { transition: "accepted" },
            },
          },
        },
      },
    },
  },
});

describe.skipIf(!live)("state machine", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("transitions only records the caller may update, and keeps a lifecycle", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(TABLES);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const viewer = await s.user("viewer");
      const outsider = await s.user("outsider");
      await s.install(MODULES, layout(owner.id));
      const tenant = await s.organization(owner, { member, viewer });
      await s.organization(outsider);
      await s.service();

      const quote = (
        await s.rows<{ id: string }>(
          "insert into sm_it.quotes (organization_id) values ($1) returning id",
          [tenant],
        )
      )[0]!.id;

      const machine = createStateMachine<"quote">({
        transport: sqlTransport(s.sql),
      });

      const subject = { type: "quote", id: quote } as const;

      const errorOf = async (
        result: PromiseLike<
          { ok: true } | { ok: false; error: { hint?: string | undefined } }
        >,
      ) => {
        const settled = await result;

        return settled.ok ? "ok" : settled.error.hint;
      };

      await s.asRole(outsider);

      expect(
        await s.hint("better_supabase.transition('quote', $1, 'sent', null)", [
          quote,
        ]),
      ).toBe("STATE_SUBJECT_NOT_FOUND");
      expect(await errorOf(machine.state(subject))).toBe(
        "STATE_SUBJECT_NOT_FOUND",
      );

      await s.asRole(viewer);

      expect(
        await s.hint("better_supabase.transition('quote', $1, 'sent', null)", [
          quote,
        ]),
      ).toBe("STATE_SUBJECT_NOT_FOUND");
      expect(await errorOf(machine.pause({ subject, reason: "look" }))).toBe(
        "STATE_SUBJECT_NOT_FOUND",
      );
      expect((await machine.state(subject).orThrow()).status).toBe("draft");

      await s.asRole(member);

      expect(
        await machine
          .transition({ subject, to: "sent", reason: "ready" })
          .orThrow(),
      ).toBe(true);

      const sent = await machine.state(subject).orThrow();

      expect(sent).toMatchObject({
        status: "sent",
        step: 2,
        steps: 3,
        progress: 0.5,
        version: 2,
        paused: false,
      });

      expect(
        await machine.pause({ subject, reason: "client away" }).orThrow(),
      ).toBe(true);
      expect((await machine.state(subject).orThrow()).pauseReason).toBe(
        "client away",
      );
      expect(await machine.resume(subject).orThrow()).toBe(true);
      expect(await machine.resume(subject).orThrow()).toBe(false);

      expect(
        await machine
          .setFlag({ subject, flag: "urgent", enabled: true })
          .orThrow(),
      ).toBe(true);
      expect(
        await machine
          .setFlag({ subject, flag: "urgent", enabled: true })
          .orThrow(),
      ).toBe(false);
      expect(
        await errorOf(machine.setFlag({ subject, flag: "vip", enabled: true })),
      ).toBe("STATE_FLAG_UNKNOWN");
      expect((await machine.state(subject).orThrow()).flags).toEqual([
        "urgent",
      ]);

      const history = await machine.history({ subject }).orThrow();

      expect(history.map((change) => [change.from, change.to])).toEqual([
        ["draft", "sent"],
      ]);
      expect(history[0]?.reason).toBe("ready");

      const stages = await machine.stages(subject).orThrow();

      expect(stages.map((stage) => stage.label)).toEqual(["draft", "sent"]);
      expect(stages[0]?.clearedAt).toBeDefined();

      await s.asRole(viewer);

      expect(await machine.history({ subject }).orThrow()).toHaveLength(1);
      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.subject_lifecycles)",
        ),
      ).toBe(1);

      await s.asRole(outsider);

      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.status_history)",
        ),
      ).toBe(0);

      await s.service();

      const types = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where tenant_id = $1 order by position",
        [tenant],
      );

      expect(types.map((row) => row.type)).toEqual(
        expect.arrayContaining([
          "quote.status_changed",
          "quote.status_paused",
          "quote.status_resumed",
          "quote.status_flagged",
        ]),
      );

      await s.asRole(member);

      expect(
        await s.hint(
          "better_supabase.transition('quote', $1, 'accepted', null)",
          [quote],
        ),
      ).toBe("STATE_APPROVAL_REQUIRED");

      const approvals = createApprovals({
        transport: sqlTransport(s.sql),
        tenant,
      });

      const request = await approvals
        .request({ subject, input: { action: "accept" } })
        .orThrow();

      await s.asRole(owner);
      await approvals.approve({ id: request.id }).orThrow();
      await s.service();

      expect(
        await s.value<string>(
          "(select status from sm_it.quotes where id = $1)",
          [quote],
        ),
      ).toBe("accepted");
    } finally {
      await s.close();
    }
  });

  it("refuses transitions while paused and clears a pause that has ended", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(TABLES);
      const owner = await s.user("owner");
      await s.install(MODULES, layout(owner.id));
      const tenant = await s.organization(owner);
      await s.service();

      const quote = (
        await s.rows<{ id: string }>(
          "insert into sm_it.quotes (organization_id) values ($1) returning id",
          [tenant],
        )
      )[0]!.id;

      await s.asRole(owner);

      expect(
        await s.hint(
          "better_supabase.pause_lifecycle('quote', $1, now() - interval '1 minute', null)",
          [quote],
        ),
      ).toBe("STATE_PAUSE_INVALID");

      await s.value(
        "better_supabase.pause_lifecycle('quote', $1, null, 'hold')",
        [quote],
      );

      expect(
        await s.hint("better_supabase.transition('quote', $1, 'sent', null)", [
          quote,
        ]),
      ).toBe("STATE_PAUSED");

      await s.service();
      await s.client.query(
        "update better_supabase.subject_lifecycles set pause_expires_at = now() - interval '1 second' where subject_id = $1",
        [quote],
      );
      await s.asRole(owner);

      expect(
        await s.value<boolean>(
          "better_supabase.transition('quote', $1, 'sent', null)",
          [quote],
        ),
      ).toBe(true);

      const state = await s.value<{ paused: boolean }>(
        "better_supabase.status_state('quote', $1)",
        [quote],
      );

      expect(state.paused).toBe(false);
    } finally {
      await s.close();
    }
  });

  it("lists the next statuses, stamps a column and checks guards inside the transition", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(`${TABLES}
alter table sm_it.quotes add column sent_at timestamptz, add column line_count integer not null default 0;
create function sm_it.quote_has_lines(quote sm_it.quotes) returns boolean
language sql stable set search_path = '' as $$ select quote.line_count > 0 $$;`);
      const owner = await s.user("owner");
      const member = await s.user("member");

      await s.install(["organizations", "outbox", "state-machine"], {
        subjects: { quote: { table: "sm_it.quotes", idType: "uuid" } },
        modules: {
          permissions: { roles: { owner: ["*"], member: [] } },
          "state-machine": {
            options: {
              machines: {
                quote: {
                  column: "status",
                  initial: "draft",
                  transitions: { draft: ["sent", "void"], sent: ["accepted"] },
                  stamps: { sent: "sent_at" },
                  guards: {
                    draft: { sent: { check: "sm_it.quote_has_lines" } },
                    sent: { accepted: { permission: "quotes.accept" } },
                  },
                },
              },
            },
          },
        },
      });

      const tenant = await s.organization(owner, { member });
      await s.service();

      const quote = (
        await s.rows<{ id: string }>(
          "insert into sm_it.quotes (organization_id) values ($1) returning id",
          [tenant],
        )
      )[0]!.id;

      const machine = createStateMachine<"quote">({
        transport: sqlTransport(s.sql),
      });

      const subject = { type: "quote", id: quote } as const;
      const next = async () => (await machine.state(subject).orThrow()).next;

      await s.asRole(member);

      expect(await next()).toEqual(["void"]);
      expect(
        await s.hint("better_supabase.transition('quote', $1, 'sent', null)", [
          quote,
        ]),
      ).toBe("STATE_GUARD_FAILED");

      await s.service();
      await s.client.query(
        "update sm_it.quotes set line_count = 1 where id = $1",
        [quote],
      );

      await s.asRole(member);

      expect(await next()).toEqual(["sent", "void"]);

      await machine.transition({ subject, to: "sent" }).orThrow();

      expect(
        await s.value<boolean>(
          "(select sent_at is not null from sm_it.quotes where id = $1)",
          [quote],
        ),
      ).toBe(true);

      expect(await next()).toEqual([]);
      expect(
        await s.hint(
          "better_supabase.transition('quote', $1, 'accepted', null)",
          [quote],
        ),
      ).toBe("STATE_TRANSITION_FORBIDDEN");

      await s.asRole(owner);

      expect(await next()).toEqual(["accepted"]);

      await machine.transition({ subject, to: "accepted" }).orThrow();

      expect((await machine.state(subject).orThrow()).status).toBe("accepted");

      await s.service();

      expect(
        await s.rows(
          "insert into sm_it.quotes (organization_id, status) values ($1, 'sent') returning sent_at is not null as stamped",
          [tenant],
        ),
      ).toEqual([{ stamped: true }]);
    } finally {
      await s.close();
    }
  });

  it("writes an enum status and an app history table with enum and domain columns", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(`${TABLES}
create type sm_it.quote_status as enum ('draft', 'sent', 'accepted', 'void');
create domain sm_it.status_label as text check (value <> '');
alter table sm_it.quotes alter column status type sm_it.quote_status using status::sm_it.quote_status;
alter table sm_it.quotes alter column status set default 'draft';
create table sm_it.quote_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  subject_type text not null,
  subject_id text not null,
  from_status sm_it.quote_status,
  to_status sm_it.status_label not null,
  created_at timestamptz not null default now()
);
grant select on sm_it.quote_history to authenticated;`);
      const owner = await s.user("owner");

      await s.install(["organizations", "outbox", "state-machine"], {
        subjects: { quote: { table: "sm_it.quotes", idType: "uuid" } },
        ownTables: { "sm_it.quote_history": "database" },
        modules: {
          "state-machine": {
            tables: { history: "sm_it.quote_history" },
            options: {
              machines: {
                quote: {
                  column: "status",
                  initial: "draft",
                  transitions: { draft: ["sent"], sent: ["accepted"] },
                },
              },
            },
          },
        },
      });

      const tenant = await s.organization(owner);
      await s.service();

      const quote = (
        await s.rows<{ id: string }>(
          "insert into sm_it.quotes (organization_id) values ($1) returning id",
          [tenant],
        )
      )[0]!.id;

      await s.asRole(owner);

      expect(
        await s.value<boolean>(
          "better_supabase.transition('quote', $1, 'sent', 'ready')",
          [quote],
        ),
      ).toBe(true);
      expect(
        await s.hint("better_supabase.transition('quote', $1, 'void', null)", [
          quote,
        ]),
      ).toBe("STATE_TRANSITION_INVALID");

      await s.service();

      expect(
        await s.rows(
          "select status::text as status from sm_it.quotes where id = $1",
          [quote],
        ),
      ).toEqual([{ status: "sent" }]);
      expect(
        await s.rows(
          "select from_status::text as from, to_status::text as to, reason from sm_it.quote_history where subject_id = $1",
          [quote],
        ),
      ).toEqual([{ from: "draft", to: "sent", reason: "ready" }]);
      expect(
        await s.value<string[]>(
          "(select array_agg(polname::text order by polname) from pg_policy where polrelid = 'sm_it.quote_history'::regclass and polpermissive)",
        ),
      ).toEqual(["bsb_quote_history_select"]);
    } finally {
      await s.close();
    }
  });

  it("locks the status column to the transactions that set the lock setting", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(TABLES);
      const owner = await s.user("owner");

      await s.install(["organizations", "outbox", "state-machine"], {
        subjects: { quote: { table: "sm_it.quotes", idType: "uuid" } },
        modules: {
          "state-machine": {
            options: {
              machines: {
                quote: {
                  column: "status",
                  initial: "draft",
                  lock: { setting: "app.quote_transition" },
                  transitions: { draft: ["sent"], sent: ["accepted"] },
                },
              },
            },
          },
        },
      });

      const tenant = await s.organization(owner);
      await s.service();

      const quote = (
        await s.rows<{ id: string }>(
          "insert into sm_it.quotes (organization_id) values ($1) returning id",
          [tenant],
        )
      )[0]!.id;

      await s.asRole(owner);

      expect(
        await s.hint("update sm_it.quotes set status = 'sent' where id = $1", [
          quote,
        ]),
      ).toBe("STATE_LOCKED");
      expect(
        await s.hint("better_supabase.transition('quote', $1, 'sent', null)", [
          quote,
        ]),
      ).toBe("STATE_LOCKED");

      await s.client.query(
        "select set_config('app.quote_transition', 'on', true)",
      );
      await s.client.query(
        "update sm_it.quotes set status = 'sent' where id = $1",
        [quote],
      );

      // Unlocked, the edges still apply.
      expect(
        await s.hint("update sm_it.quotes set status = 'draft' where id = $1", [
          quote,
        ]),
      ).toBe("STATE_TRANSITION_INVALID");

      await s.client.query(
        "select set_config('app.quote_transition', '', true)",
      );

      await s.service();

      expect(
        await s.hint(
          "update sm_it.quotes set status = 'accepted' where id = $1",
          [quote],
        ),
      ).toBe("STATE_LOCKED");

      // An import run is exempt from the lock and the edges.
      await s.client.query(
        "select set_config('better_supabase.import_run', gen_random_uuid()::text, true)",
      );
      await s.client.query(
        "update sm_it.quotes set status = 'draft' where id = $1",
        [quote],
      );

      expect(
        await s.rows<{ status: string }>(
          "select status::text as status from sm_it.quotes where id = $1",
          [quote],
        ),
      ).toEqual([{ status: "draft" }]);
    } finally {
      await s.close();
    }
  });

  it("deletes the status rows with their subject when the machine cascades", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(TABLES);
      const owner = await s.user("owner");

      await s.install(["organizations", "outbox", "state-machine"], {
        subjects: { quote: { table: "sm_it.quotes", idType: "uuid" } },
        modules: {
          "state-machine": {
            options: {
              machines: {
                quote: {
                  column: "status",
                  initial: "draft",
                  stages: true,
                  lifecycle: true,
                  cascade: true,
                  transitions: { draft: ["sent"] },
                },
              },
            },
          },
        },
      });

      const tenant = await s.organization(owner);
      await s.service();

      const ids = await s.rows<{ id: string }>(
        "insert into sm_it.quotes (organization_id) select $1 from generate_series(1, 2) returning id",
        [tenant],
      );

      const [gone, kept] = [ids[0]!.id, ids[1]!.id];

      for (const id of [gone, kept]) {
        await s.client.query(
          "update sm_it.quotes set status = 'sent' where id = $1",
          [id],
        );
      }

      const count = (table: string, id: string) =>
        s.value<string>(
          `(select count(*) from better_supabase.${table} where subject_type = 'quote' and subject_id = $1)::text`,
          [id],
        );

      for (const table of [
        "status_history",
        "status_stages",
        "subject_lifecycles",
      ]) {
        expect(Number(await count(table, gone))).toBeGreaterThan(0);
      }

      await s.client.query("delete from sm_it.quotes where id = $1", [gone]);

      for (const table of [
        "status_history",
        "status_stages",
        "subject_lifecycles",
      ]) {
        expect(await count(table, gone)).toBe("0");
        expect(Number(await count(table, kept))).toBeGreaterThan(0);
      }
    } finally {
      await s.close();
    }
  });
});
