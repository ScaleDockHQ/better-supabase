import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  modules: AnyBlocksConfig = {},
  installed: readonly string[] = [],
): string =>
  renderBlocks([...installed, "state-machine"], { modules })
    .filter((file) => file.module === "state-machine")
    .map((file) => file.contents)
    .join("\n");

describe("state machine", () => {
  it("writes a stages timeline when a machine asks for one", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              table: "public.quotes",
              column: "status",
              initial: "draft",
              stages: true,
              transitions: { draft: ["sent"], sent: ["accepted"] },
            },
          },
        },
      },
    });

    expect(sql).toContain("status_stages");
    expect(sql).toContain("cleared_at");
    expect(sql).toContain("STATE_TRANSITION_INVALID");

    const update = sql.slice(sql.indexOf("is not distinct from"));
    const guard = update.indexOf("import_run() is not null");
    const refused = update.indexOf("STATE_TRANSITION_INVALID");

    expect(guard).toBeGreaterThan(-1);
    expect(guard).toBeLessThan(refused);
  });

  it("refuses a client insert in a status the initial status can't reach", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              table: "public.quotes",
              column: "status",
              initial: "draft",
              transitions: { draft: ["sent"], sent: ["accepted"] },
            },
          },
        },
      },
    });

    const check = sql.slice(sql.indexOf("bsb_insert_status_quote()"));

    expect(check).toContain(`not in ('draft', 'sent')`);
    expect(check).toContain("security invoker");
    expect(check).toContain(
      "current_user::text = any (array['anon', 'authenticated'])",
    );
    expect(check).toContain("STATE_TRANSITION_INVALID");
    expect(sql).toContain(
      "create trigger bsb_insert_status_quote before insert on",
    );
    expect(sql.slice(sql.indexOf("bsb_transition_quote()"))).not.toContain(
      "a new record can't start in that status",
    );
  });

  it("lets a client insert the statuses insertStatuses lists, or any with *", () => {
    const machine = (insertStatuses: readonly string[]) =>
      sqlOf({
        "state-machine": {
          options: {
            machines: {
              quote: {
                table: "public.quotes",
                column: "status",
                initial: "draft",
                transitions: { draft: ["sent"], sent: ["accepted"] },
                insertStatuses,
              },
            },
          },
        },
      });

    expect(machine(["accepted"])).toContain(
      `not in ('draft', 'sent', 'accepted')`,
    );
    expect(machine(["*"])).not.toContain("bsb_insert_status_quote");
    expect(() => machine(["paid"])).toThrow(/insertStatuses: paid/u);
  });

  it("locks the status column to the functions that set a transaction setting", () => {
    const machine = (lock: unknown) =>
      sqlOf({
        "state-machine": {
          options: {
            machines: {
              quote: {
                table: "public.quotes",
                column: "status",
                initial: "draft",
                transitions: { draft: ["sent"] },
                lock,
              },
            },
          },
        },
      });

    const sql = machine({ setting: "app.quote_transition" });
    const update = sql.slice(sql.indexOf("is not distinct from"));
    const imported = update.indexOf("import_run() is not null");
    const locked = update.indexOf("STATE_LOCKED");
    const edge = update.indexOf("STATE_TRANSITION_INVALID");

    expect(sql).toContain(
      "current_setting('app.quote_transition', true), '') <> 'on'",
    );
    expect(imported).toBeLessThan(locked);
    expect(locked).toBeLessThan(edge);
    expect(machine("app.quote_transition")).toBe(sql);
    expect(machine({ setting: "app.q", value: "yes" })).toContain("<> 'yes'");
    expect(sqlOf()).not.toContain("STATE_LOCKED");
    expect(() => machine({ setting: "quote" })).toThrow(/custom setting/u);
    expect(() => machine({ setting: "app.q", value: "" })).toThrow(/value/u);
  });

  it("deletes the status rows with their subject when cascade is set", () => {
    const machine = (cascade: unknown) =>
      sqlOf({
        "state-machine": {
          options: {
            machines: {
              quote: {
                table: "public.quotes",
                column: "status",
                initial: "draft",
                stages: true,
                transitions: { draft: ["sent"] },
                cascade,
              },
            },
          },
        },
      });

    const sql = machine(true);

    expect(sql).toContain('after delete on "public"."quotes"');
    expect(sql).toContain("bsb_state_machine_quote_cascade");
    expect(sql).toContain(`"status_history" x where`);
    expect(sql).toContain(`"status_stages" x where`);
    expect(machine(false)).not.toContain("_cascade");
    expect(() => machine("yes")).toThrow(/cascade must be true or false/u);
  });

  it("names the missing initial status", () => {
    expect(() =>
      sqlOf({
        "state-machine": {
          options: {
            machines: {
              quote: {
                table: "public.quotes",
                column: "status",
                transitions: { draft: ["sent"] },
              },
            },
          },
        },
      }),
    ).toThrow("machines.quote.initial must be a status");
  });

  const quote = {
    table: "public.quotes",
    column: "status",
    initial: "draft",
    transitions: { draft: ["sent"] },
  };

  it.each([
    ["machines that are not an object", [], "machines must be an object"],
    [
      "a machine with an invalid name",
      { "bad name": quote },
      "has an invalid name",
    ],
    [
      "a machine that is not an object",
      { quote: "draft" },
      "quote must be an object",
    ],
    [
      "a machine without a table",
      { quote: { ...quote, table: 1 } },
      "needs table and column",
    ],
    [
      "an invalid column",
      { quote: { ...quote, column: "status;" } },
      "column must be a column name",
    ],
    [
      "transitions that are not an object",
      { quote: { ...quote, transitions: ["draft"] } },
      "transitions must be an object of status to statuses",
    ],
    [
      "a transition that is not a list",
      { quote: { ...quote, transitions: { draft: "sent" } } },
      "transitions.draft must be a list of statuses",
    ],
    [
      "a history that is not an object",
      { quote: { ...quote, history: true } },
      'history must be "app" or an object',
    ],
    [
      "a history without a table",
      { quote: { ...quote, history: {} } },
      "history.table is required",
    ],
    [
      "an invalid history column",
      {
        quote: {
          ...quote,
          history: { table: "public.quote_history", from: 1 },
        },
      },
      "history.from must be a column name",
    ],
    [
      "a history write that is not a boolean",
      {
        quote: {
          ...quote,
          history: { table: "public.quote_history", write: "no" },
        },
      },
      "history.write must be true or false",
    ],
    [
      "an invalid actor detail column",
      {
        quote: {
          ...quote,
          history: { table: "public.quote_history", ip: "bad column" },
        },
      },
      "history.ip must be a column name",
    ],
  ])("rejects %s", (_name, machines, message) => {
    expect(() => sqlOf({ "state-machine": { options: { machines } } })).toThrow(
      message,
    );
  });

  it("runs transition as the caller and raises for a record it can't update", () => {
    const sql = sqlOf({
      "state-machine": { options: { machines: { quote } } },
    });

    const transition =
      /function "better_supabase"\."transition"\([\s\S]*?\$\$;/.exec(sql)?.[0];

    expect(transition).toContain("security invoker");
    expect(transition).not.toContain("security definer");
    expect(transition).toContain("STATE_SUBJECT_NOT_FOUND");
    expect(transition).toContain("v_found := found;");
    expect(sql).toMatch(/bsb_transition_quote\(\)[\s\S]*?security definer/);
  });

  it("clears and numbers stages within the record's tenant and machine", () => {
    const sql = sqlOf({
      "state-machine": {
        options: { machines: { quote: { ...quote, stages: true } } },
      },
    });

    expect(sql).toContain(`where "tenant_id" = new."organization_id"
    and "subject_type" = 'quote'`);
    expect(sql).toContain(
      `where s."tenant_id" = new."organization_id" and s."subject_type" = 'quote' and s."subject_id" = new."id"::text`,
    );
  });

  it("takes the tenant column of a named table from config.recordTypes", () => {
    const sql = renderBlocks(["state-machine"], {
      modules: { "state-machine": { options: { machines: { quote } } } },
      subjects: { offer: { table: "quotes", tenant: "org_id" } },
    })
      .filter((file) => file.module === "state-machine")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain('new."org_id"');
    expect(sql).not.toContain('new."tenant_id"');
  });

  it("follows the tenant rename for a table config.recordTypes leaves out", () => {
    const sql = sqlOf(
      {
        memberships: { entities: { organization: "workspace" } },
        "state-machine": { options: { machines: { quote } } },
      },
      ["memberships"],
    );

    expect(sql).toContain('new."workspace_id"');
  });

  it("lets a caller read history, stages and lifecycles of records they can see", () => {
    const sql = sqlOf({
      "state-machine": {
        options: { machines: { quote: { ...quote, idType: "uuid" } } },
      },
    });

    expect(sql).toContain("create policy bsb_status_history_read");
    expect(sql).toContain("create policy bsb_subject_lifecycles_read");
    expect(sql).toContain(
      `when 'quote' then exists (select 1 from "public"."quotes" s where s."id" = ("better_supabase"."status_history"."subject_id")::uuid)`,
    );
  });

  it("falls back to config.recordTypes for a machine without a table", () => {
    const sql = renderBlocks(["state-machine"], {
      subjects: {
        deal: { table: "crm.deals", idType: "uuid", tenant: "org_id" },
      },
      modules: {
        "state-machine": {
          options: {
            machines: {
              deal: {
                column: "stage",
                initial: "lead",
                transitions: { lead: ["won"] },
              },
            },
          },
        },
      },
    })
      .filter((file) => file.module === "state-machine")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("create trigger bsb_transition_deal");
    expect(sql).toContain(`on "crm"."deals"`);
    expect(sql).toContain(`new."org_id"`);
    expect(sql).toContain(`s."id" = (transition.subject_id)::uuid`);
  });

  it("keeps a lifecycle row with pause, flags, a pinned version and progress", () => {
    const sql = sqlOf(
      {
        "state-machine": {
          options: {
            machines: {
              quote: {
                ...quote,
                transitions: { draft: ["sent"], sent: ["accepted", "void"] },
                lifecycle: true,
                version: 3,
                order: ["draft", "sent", "accepted"],
                flags: ["urgent"],
              },
            },
          },
        },
      },
      ["outbox"],
    );

    expect(sql).toContain("subject_lifecycles");
    expect(sql).toContain("STATE_PAUSED");
    expect(sql).toContain("STATE_FLAG_UNKNOWN");
    expect(sql).toContain("'{urgent}'::text[]");
    expect(sql).toContain(`'quote', new."id"::text, 3)`);
    expect(sql).toContain(
      "array_position('{draft,sent,accepted}'::text[], v_status)",
    );
    expect(sql).toContain("round((v_step - 1)::numeric / 2, 4)");

    for (const type of [
      "quote.status_paused",
      "quote.status_resumed",
      "quote.status_flagged",
    ]) {
      expect(sql).toContain(type);
    }

    for (const fn of [
      "pause_lifecycle",
      "resume_lifecycle",
      "set_lifecycle_flag",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `function "better_supabase"\\."${fn}"\\([^)]*\\)\\s+returns boolean\\s+language plpgsql\\s+security invoker`,
        ),
      );
    }
  });

  it("refuses lifecycle calls on a machine without lifecycle", () => {
    const sql = sqlOf({
      "state-machine": { options: { machines: { quote } } },
    });

    expect(sql).toContain("STATE_LIFECYCLE_DISABLED");
    expect(sql).not.toContain("v_op jsonb");
  });

  it("reads custom history columns in history()", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              ...quote,
              history: {
                table: "public.quote_history",
                createdAt: "at",
                subject: "quote_id",
              },
            },
          },
        },
      },
    });

    expect(sql).toContain(`from "public"."quote_history" h`);
    expect(sql).toContain(
      `h."quote_id" = better_supabase.try_column_type(list_status_history.subject_id, (null::"public"."quote_history")."quote_id")`,
    );
    expect(sql).toContain(`order by h."at" desc`);
  });

  it("writes the actor columns the history table declares by their usual names", () => {
    const render = (columns: readonly string[]): string =>
      renderBlocks(["state-machine"], {
        modules: {
          "state-machine": {
            options: {
              machines: {
                quote: { ...quote, history: { table: "public.quote_history" } },
              },
            },
          },
        },
        declaredColumns: { "public.quote_history": columns },
      })
        .filter((file) => file.module === "state-machine")
        .map((file) => file.contents)
        .join("\n");

    const insert = (sql: string): string =>
      /insert into "public"."quote_history"[^;]*;/u.exec(sql)![0];

    const named = insert(render(["actor_name", "user_agent", "ip"]));

    expect(named).toContain(`"actor_name"`);
    expect(named).toContain(`"user_agent"`);
    expect(named).toContain(`"ip"`);
    expect(insert(render([]))).not.toContain(`"actor_name"`);
  });

  it("names a machine without the lifecycles table", () => {
    expect(() =>
      sqlOf({
        "state-machine": {
          tables: { lifecycles: null },
          options: { machines: { quote: { ...quote, lifecycle: true } } },
        },
      }),
    ).toThrow("machines.quote.lifecycle needs the lifecycles table");
  });

  it.each([
    [
      "version without lifecycle",
      { ...quote, version: 2 },
      "version and flags need lifecycle: true",
    ],
    [
      "flags without lifecycle",
      { ...quote, flags: ["urgent"] },
      "version and flags need lifecycle: true",
    ],
    [
      "a version that is not a positive integer",
      { ...quote, lifecycle: true, version: 0 },
      "version must be a positive integer",
    ],
    [
      "a lifecycle that is not a boolean",
      { ...quote, lifecycle: "yes" },
      "lifecycle must be true or false",
    ],
    [
      "an order with an unknown status",
      { ...quote, order: ["draft", "won"] },
      "order: won is not a status",
    ],
    [
      "an order with a duplicate",
      { ...quote, order: ["draft", "draft"] },
      "order must be a list of distinct statuses",
    ],
    [
      "an invalid flag name",
      { ...quote, lifecycle: true, flags: ["Urgent!"] },
      "flags: Urgent! must be lowercase",
    ],
    [
      "an invalid id type",
      { ...quote, idType: "uuid;" },
      "idType must be a type name",
    ],
  ])("rejects %s", (_name, entry, message) => {
    expect(() =>
      sqlOf({ "state-machine": { options: { machines: { quote: entry } } } }),
    ).toThrow(message);
  });

  it("rejects a registered subject without a tenant", () => {
    expect(() =>
      renderBlocks(["state-machine"], {
        subjects: { note: { table: "public.notes", tenant: false } },
        modules: {
          "state-machine": {
            options: {
              machines: {
                note: {
                  column: "status",
                  initial: "draft",
                  transitions: { draft: [] },
                },
              },
            },
          },
        },
      }),
    ).toThrow("config.recordTypes.note has no tenant column");
  });

  it("reads custom id, tenant and history columns", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              ...quote,
              id: "quote_id",
              tenant: "org_id",
              history: { table: "public.quote_history", from: "was" },
            },
          },
        },
      },
    });

    expect(sql).toContain(`"quote_id"`);
    expect(sql).toContain(`"org_id"`);
    expect(sql).toContain(`"quote_history"`);
    expect(sql).toContain(`"was"`);
  });

  const machineSql = (history: unknown): string =>
    sqlOf({
      "state-machine": {
        options: { machines: { quote: { ...quote, history } } },
      },
    });

  it("keeps the actor details in its own history table", () => {
    const sql = machineSql(undefined);

    expect(sql).toContain('"actor_name" text,');
    expect(sql).toContain('"ip_address" inet,');
    expect(sql).toContain(
      `regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip"`,
    );
    expect(sql).toContain(
      "nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet",
    );
    expect(sql).toContain("reason text default null, actor jsonb default null");
    expect(sql).toContain("STATE_ACTOR_INVALID");
  });

  it("takes who made a status change from the service role only", () => {
    expect(machineSql(undefined)).toContain(
      `perform set_config('better_supabase.transition_actor', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then coalesce(transition.actor::text, '') else coalesce(nullif(transition.actor - array['id', 'name', 'email'], '{}'::jsonb)::text, '') end, true);`,
    );
  });

  it("writes no history for history: app and refuses to read it", () => {
    const sql = machineSql("app");

    expect(sql).not.toContain('insert into "better_supabase"."status_history"');
    expect(sql).not.toContain("insert into better_supabase.status_history");
    expect(sql).toContain("STATE_HISTORY_APP");
  });

  it("only reads an app history table with write: false", () => {
    const sql = machineSql({
      table: "public.quote_history",
      write: false,
      actorName: "who",
    });

    expect(sql).not.toContain(`insert into "public"."quote_history"`);
    expect(sql).toContain(`h."who"::text as "actorName"`);
    expect(sql).toContain(`null::text as "userAgent"`);
  });

  it("writes the mapped actor details to an app history table", () => {
    const sql = machineSql({
      table: "public.quote_history",
      actorEmail: "email",
      userAgent: "agent",
    });

    expect(sql).toMatch(
      /insert into "public"\."quote_history" \([^)]*"email", "agent"\)/,
    );
  });

  it("stamps a column when a record enters a status", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: { quote: { ...quote, stamps: { sent: "sent_at" } } },
        },
      },
    });

    expect(sql).toContain(
      `if new."status"::text = 'sent' and new."sent_at" is null and not`,
    );
    expect(sql).toContain(`if new."status"::text = 'sent' then
      new."sent_at" := now();`);
  });

  it("checks a transition's permission and function inside the trigger", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              ...quote,
              guards: {
                draft: {
                  sent: {
                    permission: "quotes.send",
                    check: "public.quote_has_lines",
                  },
                },
              },
            },
          },
        },
      },
    });

    const update = sql.slice(sql.indexOf("is not distinct from"));

    expect(update).toContain(
      `if old."status"::text = 'draft' and new."status"::text = 'sent' then`,
    );
    expect(update).toContain("'quotes.send'");
    expect(update).toContain("STATE_TRANSITION_FORBIDDEN");
    expect(update).toContain(
      `coalesce("public"."quote_has_lines"(new), false)`,
    );
    expect(update).toContain("STATE_GUARD_FAILED");
    expect(sql).toContain(`v_next := array_remove(v_next, 'sent');`);
  });

  it("checks only the permission of a guard without a function, and empties next while paused", () => {
    const sql = sqlOf({
      "state-machine": {
        options: {
          machines: {
            quote: {
              ...quote,
              lifecycle: true,
              stamps: { draft: "drafted_at" },
              guards: { draft: { sent: { permission: "quotes.send" } } },
            },
          },
        },
      },
    });

    expect(sql).toContain("STATE_TRANSITION_FORBIDDEN");
    expect(sql).not.toContain("STATE_GUARD_FAILED");
    expect(sql).toContain(
      `if new."status"::text = 'draft' and new."drafted_at" is null`,
    );
    expect(sql).toContain(`if v_paused then
        v_next := '{}'::text[];`);
  });

  it("accepts stamps and guards on a workflow machine", () => {
    const sql = sqlOf(
      {
        "state-machine": {
          options: {
            machines: {
              change: {
                table: "public.changes",
                column: "status",
                workflow: "changes",
                stamps: { approved: "approved_at" },
                guards: { review: { approved: { check: "approve_ok" } } },
              },
            },
          },
        },
      },
      ["workflow-editor"],
    );

    expect(sql).toContain(`new."approved_at" := now();`);
    expect(sql).toContain(`coalesce("public"."approve_ok"(new), false)`);
    expect(sql).toContain("-> 'transitions' -> v_status");
  });

  it("lists no next status for a machine without transitions", () => {
    const sql = sqlOf({
      "state-machine": {
        options: { machines: { quote: { ...quote, transitions: {} } } },
      },
    });

    expect(sql).toContain("v_next := '{}'::text[];");
  });

  it("renders nothing in custom mode", () => {
    expect(
      sqlOf({
        "state-machine": { mode: "custom", options: { machines: { quote } } },
      }),
    ).not.toContain("bsb_transition_quote");
  });

  it.each([
    [
      "requiresApproval without the approvals module",
      { quote: { ...quote, requiresApproval: { draft: ["sent"] } } },
      "needs the approvals module",
    ],
    [
      "requiresApproval that is not an object",
      { quote: { ...quote, requiresApproval: ["sent"] } },
      "requiresApproval must be an object of status to statuses",
    ],
    [
      "a workflow machine without the workflow-editor module",
      {
        quote: { table: "public.quotes", column: "status", workflow: "quotes" },
      },
      "needs the workflow-editor module",
    ],
  ])("refuses %s", (_name, machines, message) => {
    expect(() => sqlOf({ "state-machine": { options: { machines } } })).toThrow(
      message,
    );
  });

  it("returns the statuses a record may move to from status_state", () => {
    const sql = sqlOf({
      "state-machine": { options: { machines: { quote } } },
    });

    expect(sql).toContain(
      `v_next := case v_status when 'draft' then '{sent}'::text[] else '{}'::text[] end;`,
    );
    expect(sql).toContain("'next', to_jsonb(v_next)");
  });

  it.each([
    [
      "a stamp for an unknown status",
      { stamps: { paid: "paid_at" } },
      "stamps: paid is not a status",
    ],
    [
      "a stamp that is not a column",
      { stamps: { sent: "sent at" } },
      "stamps.sent must be a column name",
    ],
    [
      "a guard on an edge the machine lacks",
      { guards: { sent: { draft: { permission: "quotes.send" } } } },
      "sent to draft is not an allowed transition",
    ],
    [
      "an empty guard",
      { guards: { draft: { sent: {} } } },
      "takes permission, check or both",
    ],
    [
      "guards that are not an object",
      { guards: ["draft"] },
      "guards must be an object",
    ],
    [
      "a guard with an unknown key",
      { guards: { draft: { sent: { role: "admin" } } } },
      "takes permission, check or both",
    ],
    [
      "a guard target list that is not an object",
      { guards: { draft: "sent" } },
      "guards.draft must be an object",
    ],
    [
      "a guard function that is not a string",
      { guards: { draft: { sent: { check: 1 } } } },
      "check must be a function name",
    ],
    [
      "stamps that are not an object",
      { stamps: "sent_at" },
      "stamps must be an object",
    ],
    [
      "an empty permission key",
      { guards: { draft: { sent: { permission: "" } } } },
      "permission must be a permission key",
    ],
    [
      "a stamp on the initial status that is not a string",
      { stamps: { draft: 1 } },
      "stamps.draft must be a column name",
    ],
    [
      "a guard function that is not a name",
      { guards: { draft: { sent: { check: "x; drop table y" } } } },
      "check must be a function name",
    ],
  ])("rejects %s", (_name, extra, message) => {
    expect(() =>
      sqlOf({
        "state-machine": {
          options: { machines: { quote: { ...quote, ...extra } } },
        },
      }),
    ).toThrow(message);
  });
});
