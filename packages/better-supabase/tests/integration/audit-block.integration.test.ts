import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { createAudit, exportAuditLog } from "../../src/blocks/audit/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

async function lines(stream: ReadableStream<Uint8Array>) {
  const text = await new Response(stream).text();

  return text
    .trim()
    .split("\n")
    .filter(Boolean)
    .map((line) => JSON.parse(line) as Record<string, unknown>);
}

describe.skipIf(!live)("audit block", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("exports one tenant's entries as NDJSON and OCSF, in pages", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "audit"], {
        modules: {
          organizations: { audit: false },
          audit: { options: { readPolicy: true } },
        },
      });
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      const other = await s.organization(await s.user("other"));
      await s.service();

      for (const [type, tenant] of [
        ["deal.created", organization],
        ["deal.deleted", organization],
        ["api_key.revoked", organization],
        ["deal.created", other],
      ] as const) {
        await s.client.query(
          "select better_supabase.audit_event($1, outcome => 'success', record_id => 'r1', tenant => $2)",
          [type, tenant],
        );
      }

      const ndjson = await lines(
        exportAuditLog(s.sql, { organizationId: organization, batch: 2 }),
      );

      expect(
        ndjson
          .filter((entry) => entry["op"] === "event")
          .map((entry) => entry["eventType"]),
      ).toEqual(["deal.created", "deal.deleted", "api_key.revoked"]);
      expect(new Set(ndjson.map((entry) => entry["organizationId"]))).toEqual(
        new Set([organization]),
      );

      const ocsf = await lines(
        exportAuditLog(s.sql, {
          organizationId: organization,
          format: "ocsf",
          product: { name: "Acme" },
        }),
      );

      expect(
        ocsf
          .filter((event) => event["class_uid"] === 6003)
          .map((event) => event["type_uid"]),
      ).toEqual([600_301, 600_304]);
      // API key events are User Management (3007) since the OCSF class mapping.
      expect(
        ocsf
          .filter((event) => event["class_uid"] === 3007)
          .map((event) => event["activity_name"]),
      ).toHaveLength(1);

      // With the read policy, a member reads only their own tenant.
      await s.asRole(owner);

      expect(
        await lines(exportAuditLog(s.sql, { organizationId: other })),
      ).toEqual([]);
    } finally {
      await s.close();
    }
  });

  it("maps values in the app's own log and labels tenants from the app's table", async () => {
    const s = await BlockSession.open(pool);
    const suffix = crypto.randomUUID().slice(0, 8);
    const log = `public.bsb_activity_${suffix}`;
    const workspaces = `public.bsb_workspaces_${suffix}`;

    try {
      await s.client.query(`
        create table ${workspaces} (workspace_id uuid primary key, title text);
        create table ${log} (
          id bigint generated always as identity primary key,
          workspace_id uuid,
          occurred_at timestamptz not null default now(),
          event_type text, category text, outcome text, source text,
          target_type text, record_id text, actor_id uuid, actor_type text,
          scope text, workspace_name text, metadata jsonb
        );`);
      await s.install(["audit"], {
        ownTables: { [log]: "app.sql" },
        modules: {
          audit: {
            tables: { log },
            columns: {
              log: {
                tenant: "workspace_id",
                actorKind: "actor_type",
                tenantLabel: "workspace_name",
                scope: "scope",
                table: null,
                op: null,
                old: null,
                new: null,
                changed: null,
                actorRole: null,
                impersonatedBy: null,
                impersonationReason: null,
                supportSession: null,
                idempotencyKey: null,
              },
            },
            options: {
              values: {
                scope: { tenant: "workspace", platform: "global" },
                actorKind: { service: "api" },
                outcome: { success: "ok", failure: "error" },
                category: { system: "platform", billing: "invoicing" },
              },
              tenantLabel: `${workspaces}.title`,
              tenantLabelKey: "workspace_id",
            },
          },
        },
      });
      const workspace = crypto.randomUUID();
      await s.client.query(
        `insert into ${workspaces} values ($1, 'North office')`,
        [workspace],
      );
      await s.service();
      await s.client.query(
        "select better_supabase.audit_event('deal.lost', category => 'billing', outcome => 'failure', tenant => $1)",
        [workspace],
      );
      await s.client.query("select better_supabase.audit_event('system.ping')");

      const { rows } = await s.client.query<Record<string, string | null>>(
        `select event_type, category, outcome, scope, actor_type, workspace_name from ${log} order by id`,
      );

      expect(rows).toEqual([
        {
          event_type: "deal.lost",
          category: "invoicing",
          outcome: "error",
          scope: "workspace",
          actor_type: "api",
          workspace_name: "North office",
        },
        {
          event_type: "system.ping",
          category: "platform",
          outcome: "ok",
          scope: "global",
          actor_type: "api",
          workspace_name: null,
        },
      ]);

      const audit = createAudit({ transport: sqlTransport(s.sql) });
      const page = await audit.list({ limit: 10 }).orThrow();

      expect(
        page.entries.map(
          ({ eventType, category, outcome, scope, actorKind }) => ({
            eventType,
            category,
            outcome,
            scope,
            actorKind,
          }),
        ),
      ).toEqual([
        {
          eventType: "system.ping",
          category: "system",
          outcome: "success",
          scope: "platform",
          actorKind: "service",
        },
        {
          eventType: "deal.lost",
          category: "billing",
          outcome: "failure",
          scope: "tenant",
          actorKind: "service",
        },
      ]);
    } finally {
      await s.close();
    }
  });

  it("takes the actor context from definer functions through audit_event_trusted only", async () => {
    const s = await BlockSession.open(pool);
    const fn = `public.bsb_save_role_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.install(["audit"], {
        modules: {
          audit: { options: { eventRoles: ["service_role", "authenticated"] } },
        },
      });
      await s.client.query(`
        create function ${fn}() returns text
        language sql security definer set search_path = '' as $$
          select better_supabase.audit_event_trusted(
            event_type => 'role.saved',
            actor_kind => 'support',
            actor_label => 'Support desk',
            scope => 'platform'
          )
        $$;
        grant execute on function ${fn}() to authenticated;`);
      const staff = await s.user("staff");
      await s.asRole(staff);
      const trusted = await s.value<string>(`${fn}()`);

      const forged = await s.value<string>(
        `better_supabase.audit_event(event_type => 'role.forged', actor_kind => 'support', actor_label => 'Forged', scope => 'platform', actor_id => gen_random_uuid())`,
      );

      expect(
        await s.hint(
          `better_supabase.audit_event_trusted(event_type => 'role.direct', actor_kind => 'support')`,
        ),
      ).toMatch(/permission denied for function audit_event_trusted/);

      await s.service();

      const rows = await s.rows<Record<string, unknown>>(
        `select event_type, actor_id::text, actor_kind, actor_label, scope
         from better_supabase.audit_events where id::text = any ($1) order by event_type`,
        [[trusted, forged]],
      );

      expect(rows).toEqual([
        {
          event_type: "role.forged",
          actor_id: staff.id,
          actor_kind: "user",
          actor_label: staff.email,
          scope: "platform",
        },
        {
          event_type: "role.saved",
          actor_id: staff.id,
          actor_kind: "support",
          actor_label: "Support desk",
          scope: "platform",
        },
      ]);
    } finally {
      await s.close();
    }
  });

  it("breaks ties on an adopted log's bigint id as a number", async () => {
    const s = await BlockSession.open(pool);
    const log = `public.bsb_tie_log_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.client.query(`
        create table ${log} (
          id bigint generated always as identity primary key,
          organization_id uuid,
          occurred_at timestamptz not null default now(),
          event_type text, category text, outcome text, source text,
          target_type text, record_id text, actor_id uuid, metadata jsonb,
          actor_kind text
        );`);
      await s.install(["audit"], {
        ownTables: { [log]: "app.sql" },
        idTypes: { [log]: { id: "bigint" } },
        modules: {
          audit: {
            tables: { log },
            columns: {
              log: {
                actorKind: "actor_kind",
                table: null,
                op: null,
                old: null,
                new: null,
                changed: null,
                actorRole: null,
                impersonatedBy: null,
                impersonationReason: null,
                supportSession: null,
                idempotencyKey: null,
              },
            },
          },
        },
      });
      // One statement, so the twelve entries share their time.
      await s.client.query(
        `insert into ${log} (event_type) select 'step.' || n from generate_series(1, 12) n`,
      );
      await s.service();

      const ids: number[] = [];
      let last: { id: string; at: string } | undefined;

      for (let page = 0; page < 3; page += 1) {
        const entries = await s.value<{ id: string; occurredAt: string }[]>(
          "better_supabase.list_audit_events(cursor_at => $1::timestamptz, cursor_id => $2, max_items => 5)",
          [last?.at ?? null, last?.id ?? null],
        );

        ids.push(...entries.map((entry) => Number(entry.id)));
        const tail = entries.at(-1)!;
        last = { id: tail.id, at: tail.occurredAt };
      }

      expect(ids).toEqual([12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1]);
    } finally {
      await s.close();
    }
  });

  it("fills a column of the app's own log derived from the actor through a generated column", async () => {
    const s = await BlockSession.open(pool);
    const log = `public.bsb_staff_log_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.client.query(`
        create table ${log} (
          id bigint generated always as identity primary key,
          organization_id uuid,
          occurred_at timestamptz not null default now(),
          event_type text, category text, outcome text, source text,
          target_type text, record_id text, actor_id uuid, metadata jsonb,
          actor_kind text,
          actor_is_platform_admin boolean not null
            generated always as (coalesce(actor_kind = 'platform_admin', false)) stored
        );`);
      await s.install(["audit"], {
        ownTables: { [log]: "app.sql" },
        modules: {
          audit: {
            tables: { log },
            columns: {
              log: {
                actorKind: "actor_kind",
                table: null,
                op: null,
                old: null,
                new: null,
                changed: null,
                actorRole: null,
                impersonatedBy: null,
                impersonationReason: null,
                supportSession: null,
                idempotencyKey: null,
              },
            },
            options: {
              values: { actorKind: { support: "platform_admin" } },
              eventRoles: ["service_role", "authenticated"],
            },
          },
        },
      });
      const audit = createAudit({ transport: sqlTransport(s.sql) });
      await s.service();
      await audit
        .record({ eventType: "role.changed", actorKind: "support" })
        .orThrow();
      await audit.record({ eventType: "job.ran" }).orThrow();
      const staff = await s.user("staff");
      const member = await s.user("member");
      await s.asRole(staff, { act: { sub: staff.id, kind: "support" } });

      await expect(
        audit.record({ eventType: "member.viewed" }).orThrow(),
      ).rejects.toMatchObject({ error: { hint: "ACTOR_READ_ONLY" } });

      await s.asRole(member);
      await audit.record({ eventType: "invoice.sent" }).orThrow();
      await s.service();

      expect(
        await s.rows(
          `select event_type, actor_kind, actor_is_platform_admin from ${log} order by id`,
        ),
      ).toEqual([
        {
          event_type: "role.changed",
          actor_kind: "platform_admin",
          actor_is_platform_admin: true,
        },
        {
          event_type: "job.ran",
          actor_kind: "service",
          actor_is_platform_admin: false,
        },
        {
          event_type: "invoice.sent",
          actor_kind: "user",
          actor_is_platform_admin: false,
        },
      ]);
    } finally {
      await s.close();
    }
  });

  it("records events with a request id, a scope and metadata in the app's columns", async () => {
    const s = await BlockSession.open(pool);
    const suffix = crypto.randomUUID().slice(0, 8);
    const log = `public.bsb_activity_${suffix}`;

    try {
      await s.client.query(`
        create table ${log} (
          id bigint generated always as identity primary key,
          workspace_id uuid,
          occurred_at timestamptz not null default now(),
          event_type text, category text, outcome text, source text,
          target_type text, record_id text, actor_id uuid, metadata jsonb,
          request_ref text, scope text, ticket_id uuid,
          priority integer not null default 3
        );`);
      await s.install(["audit"], {
        ownTables: { [log]: "app.sql" },
        modules: {
          audit: {
            tables: { log },
            columns: {
              log: {
                tenant: "workspace_id",
                requestId: "request_ref",
                scope: "scope",
                table: null,
                op: null,
                old: null,
                new: null,
                changed: null,
                actorRole: null,
                impersonatedBy: null,
                impersonationReason: null,
                supportSession: null,
                idempotencyKey: null,
              },
            },
            options: {
              values: { scope: { platform: "global" } },
              metadataColumns: { ticket_id: "ticketId", priority: "priority" },
              eventRoles: ["service_role", "authenticated"],
            },
          },
        },
      });
      const workspace = crypto.randomUUID();
      const ticket = crypto.randomUUID();
      const audit = createAudit({ transport: sqlTransport(s.sql) });
      await s.service();

      const id = await audit
        .record({
          eventType: "ticket.escalated",
          organizationId: workspace,
          requestId: "req-1",
          scope: "region",
          metadata: { ticketId: ticket, priority: 2, note: "kept" },
        })
        .orThrow();

      await audit
        .record({
          eventType: "system.ping",
          scope: "platform",
          metadata: { ticketId: null },
        })
        .orThrow();
      const user = await s.user("member");
      await s.asRole(user);
      await audit
        .record({
          eventType: "ticket.viewed",
          organizationId: workspace,
          requestId: "forged",
          scope: "forged",
        })
        .orThrow();
      await s.service();

      const { rows } = await s.client.query<Record<string, unknown>>(
        `select id::text, event_type, request_ref, scope, ticket_id, priority, metadata from ${log} order by id`,
      );

      expect(rows).toEqual([
        {
          id,
          event_type: "ticket.escalated",
          request_ref: "req-1",
          scope: "region",
          ticket_id: ticket,
          priority: 2,
          metadata: { note: "kept" },
        },
        {
          id: expect.any(String),
          event_type: "system.ping",
          request_ref: null,
          scope: "global",
          ticket_id: null,
          priority: 3,
          metadata: {},
        },
        {
          id: expect.any(String),
          event_type: "ticket.viewed",
          request_ref: null,
          scope: "tenant",
          ticket_id: null,
          priority: 3,
          metadata: {},
        },
      ]);

      const listed = await createAudit<{
        ticket_id: string | null;
        priority: number;
      }>({ transport: sqlTransport(s.sql) })
        .list({ organizationId: workspace, order: "asc" })
        .orThrow();

      expect(
        listed.entries.map((entry) => [entry.eventType, entry.columns]),
      ).toEqual([
        ["ticket.escalated", { ticket_id: ticket, priority: 2 }],
        ["ticket.viewed", { ticket_id: null, priority: 3 }],
      ]);
    } finally {
      await s.close();
    }
  });

  it("lists, reveals and exports through list_audit_events as the caller", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "audit"], {
        modules: {
          organizations: { audit: false },
          audit: { options: { readPolicy: true, restricted: true } },
        },
      });
      const owner = await s.user("owner");
      const outsider = await s.user("outsider");
      const organization = await s.organization(owner);
      await s.service();

      for (const [type, summary] of [
        ["invoice.sent", "=SUM(1)"],
        ["invoice.paid", "Paid, in full"],
        ["member.added", "Added"],
      ] as const) {
        await s.client.query(
          `select better_supabase.audit_event($1, record_id => 'r1', tenant => $2, summary => $3,
             restricted => '{"card": "4242"}')`,
          [type, organization, summary],
        );
      }

      const audit = createAudit({ transport: sqlTransport(s.sql) });

      await s.asRole(owner);

      const first = await audit
        .list({ organizationId: organization, limit: 2 })
        .orThrow();

      expect(first.entries.map((entry) => entry.eventType)).toEqual([
        "member.added",
        "invoice.paid",
      ]);
      expect(first.entries[0]).toMatchObject({
        tenant: organization,
        record: "r1",
        summary: "Added",
      });

      const second = await audit
        .list({ organizationId: organization, limit: 2, cursor: first.next })
        .orThrow();

      expect(second.entries.map((entry) => entry.eventType)).toEqual([
        "invoice.sent",
      ]);
      expect(second.next).toBeUndefined();

      const third = await audit
        .list({
          organizationId: organization,
          limit: 1,
          cursor: {
            occurredAt: first.entries[1]!.occurredAt,
            id: first.entries[1]!.id,
          },
          count: true,
        })
        .orThrow();

      expect(third.entries.map((entry) => entry.eventType)).toEqual([
        "invoice.sent",
      ]);
      expect(third.total).toBe(3);

      const details = await audit.reveal(first.entries[0]!.id).orThrow();

      expect(details.entry).toBe(first.entries[0]!.id);
      expect(details.metadata ?? details.changes).toBeDefined();

      const csv = await new Response(
        audit.export({ organizationId: organization, format: "csv", batch: 2 }),
      ).text();

      const rows = csv.trim().split("\r\n");

      // The three events and the audit.revealed entry the reveal wrote.
      expect(rows).toHaveLength(5);
      expect(rows[0]!.startsWith("id,occurredAt,op,eventType")).toBe(true);
      expect(csv).toContain(`'=SUM(1)`);
      expect(csv).toContain(`"Paid, in full"`);

      const ocsf = (
        await new Response(
          audit.export({
            organizationId: organization,
            format: "ocsf",
            product: { name: "Example" },
          }),
        ).text()
      )
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line) as Record<string, unknown>);

      expect(ocsf.map((event) => event["class_uid"])).toEqual([
        6003, 6003, 6003, 6003,
      ]);

      const stored = new Map<string, string>();

      const target = await audit
        .exportToStorage({
          organizationId: organization,
          storage: {
            from: () => ({
              upload: async (path, body) => {
                stored.set(path, await body.text());

                return { data: { path }, error: null };
              },
              createSignedUrl: async (path) => ({
                data: { signedUrl: `https://storage.test/${path}` },
                error: null,
              }),
            }),
          },
          bucket: "exports",
          path: `${organization}/audit.ndjson`,
          signedUrlTtl: 60,
        })
        .orThrow();

      expect(target.url).toBe(
        `https://storage.test/${organization}/audit.ndjson`,
      );
      expect(stored.get(target.path)!.trim().split("\n")).toHaveLength(4);

      const revealed = await new Response(
        audit.export({
          organizationId: organization,
          eventType: ["invoice.sent", "invoice.paid"],
          order: "asc",
          format: "csv",
          preamble: ["Invoices"],
          columns: [
            "eventType",
            { key: "restricted.metadata", label: "Details" },
          ],
        }),
      ).text();

      expect(revealed.split("\r\n")).toEqual([
        "Invoices",
        "eventType,Details",
        `invoice.sent,"{""card"":""4242""}"`,
        `invoice.paid,"{""card"":""4242""}"`,
        "",
      ]);

      const ids = (
        await audit
          .list({
            organizationId: organization,
            eventType: ["invoice.sent", "invoice.paid"],
            order: "asc",
          })
          .orThrow()
      ).entries.map((entry) => entry.id);

      const exported = await audit
        .list({ organizationId: organization, eventType: "audit.revealed" })
        .orThrow();

      expect(exported.entries[0]?.metadata).toEqual({ entries: ids });

      await s.asRole(outsider);

      expect(
        (await audit.list({ organizationId: organization }).orThrow()).entries,
      ).toEqual([]);

      const hidden = await audit.reveal(first.entries[0]!.id);

      expect(hidden.ok ? undefined : hidden.error).toMatchObject({
        kind: "not_found",
        hint: "AUDIT_ENTRY_NOT_FOUND",
      });
    } finally {
      await s.close();
    }
  });
});
