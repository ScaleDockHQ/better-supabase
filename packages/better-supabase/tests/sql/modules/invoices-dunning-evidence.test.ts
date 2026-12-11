import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

// options.dunningEvidence: evidence columns on the dunning history and
// record_invoice_reminder for a reminder the app sent itself.
const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const EVIDENCE: AnyBlocksConfig = {
  invoices: { options: { dunningEvidence: true } },
};

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const sqlOf = (modules: AnyBlocksConfig = {}): string =>
  renderBlocks(["outbox", "invoices"], { modules })
    .filter((file) => file.module === "invoices")
    .map((file) => file.contents)
    .join("\n");

describe("dunning evidence, rendered", () => {
  it("leaves the evidence and record_invoice_reminder out by default", () => {
    const sql = sqlOf();

    expect(sql).not.toContain('"record_invoice_reminder"(');
    expect(sql).not.toContain('"provider_message_id"');
  });

  it("adds the columns and the function with dunningEvidence", () => {
    const sql = sqlOf(EVIDENCE);

    expect(sql).toMatch(
      /alter table "better_supabase"\."invoice_dunning_history" add column (if not exists )?"provider_message_id" text;/u,
    );
    expect(sql).toContain('"record_invoice_reminder"(invoice uuid');
    expect(sql).toContain("'providerMessageId', x.\"provider_message_id\"");
  });

  it("writes only the evidence columns an adopted history table keeps", () => {
    const sql = renderBlocks(["outbox", "invoices"], {
      modules: {
        invoices: {
          options: { dunningEvidence: true },
          tables: { dunningHistory: "public.invoice_reminder_sends" },
          columns: {
            dunningHistory: {
              tenant: "organization_id",
              providerMessageId: "provider_message_id",
              metadata: null,
              sentBy: "actor_user_id",
            },
          },
        },
      },
      ownTables: { "public.invoice_reminder_sends": "app.sql" },
    })
      .filter((file) => file.module === "invoices")
      .map((file) => file.contents)
      .join("\n");

    const start = sql.indexOf('"record_invoice_reminder"(');
    const body = sql.slice(start, sql.indexOf("$$;", start));

    expect(body).toContain('"actor_user_id"');
    expect(body).not.toContain('"metadata"');
    expect(sql).not.toMatch(
      /alter table "public"\."invoice_reminder_sends" add column if not exists "metadata"/u,
    );
  });
});

describe("recording a reminder the app sent", { timeout: 60_000 }, () => {
  it("keeps the evidence, moves the level and lets the run send only later levels", async () => {
    const files = renderBlocks(["outbox", "invoices"], { modules: EVIDENCE });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        `do $$
declare
  v_invoice uuid;
  v_result jsonb;
  v_history jsonb;
  v_hint text;
  v_count integer;
begin
  ${SERVICE}
  v_invoice := (better_supabase.issue_invoice((better_supabase.create_invoice('${TENANT}', '{"title": "Work", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid, current_date) ->> 'id')::uuid;
  perform better_supabase.set_invoice_dunning_levels('${TENANT}',
    '[{"daysAfterDue": 0, "templateKey": "first"}, {"daysAfterDue": 60, "templateKey": "second"}]'::jsonb);
  v_result := better_supabase.record_invoice_reminder(v_invoice, 1, jsonb_build_object(
    'recipient', 'billing@example.com', 'subject', 'Reminder', 'providerMessageId', 'msg-1',
    'attachments', jsonb_build_array('invoice.pdf'), 'metadata', jsonb_build_object('workflowRunId', 'run-1')));
  if (v_result ->> 'level')::integer <> 1 or (select dunning_level from better_supabase.invoices where id = v_invoice) <> 1 then
    raise exception 'level %', v_result;
  end if;
  v_history := better_supabase.list_invoice_dunning_history(v_invoice);
  if jsonb_array_length(v_history) <> 1 or v_history -> 0 ->> 'recipient' <> 'billing@example.com'
    or v_history -> 0 ->> 'providerMessageId' <> 'msg-1' or v_history -> 0 -> 'attachments' <> '["invoice.pdf"]'::jsonb
    or v_history -> 0 -> 'metadata' ->> 'workflowRunId' <> 'run-1' then
    raise exception 'history %', v_history;
  end if;
  if not exists (select 1 from better_supabase.outbox_events e where e.type = 'invoice.reminder_sent' and e.payload ->> 'invoiceId' = v_invoice::text) then
    raise exception 'no reminder_sent event';
  end if;
  -- The run sends nothing again for level 1, and level 2 when it is due.
  if better_supabase.run_invoice_dunning('${TENANT}', current_date + 40) <> 0 then
    raise exception 'the run sent level 1 again';
  end if;
  v_count := better_supabase.run_invoice_dunning('${TENANT}', current_date + 100);
  if v_count <> 1 or (select dunning_level from better_supabase.invoices where id = v_invoice) <> 2 then
    raise exception 'the run did not reach level 2: % %', v_count, (select dunning_level from better_supabase.invoices x where x.id = v_invoice);
  end if;
  begin
    perform better_supabase.record_invoice_reminder(v_invoice, null, '{"attachments": "invoice.pdf"}'::jsonb);
    v_hint := 'none';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint <> 'INVOICE_REMINDER_INVALID' then
    raise exception 'bad evidence: %', v_hint;
  end if;
  begin
    perform better_supabase.record_invoice_reminder(v_invoice, 7, null);
    v_hint := 'none';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint <> 'INVOICE_DUNNING_LEVEL_NOT_FOUND' then
    raise exception 'unknown level: %', v_hint;
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
