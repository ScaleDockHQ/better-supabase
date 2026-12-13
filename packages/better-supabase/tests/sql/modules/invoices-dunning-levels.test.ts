import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

// run_invoice_dunning moves an invoice one level a run and keeps the gap
// between two levels after the earlier reminder, so a late first run never
// skips the first reminder.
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

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

describe("dunning levels", { timeout: 60_000 }, () => {
  it("sends every level in order and waits the gap after the reminder before", async () => {
    const files = renderBlocks(["outbox", "invoices"], {});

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
  v_level integer;
  v_count integer;
begin
  ${SERVICE}
  perform better_supabase.set_invoice_dunning_levels('${TENANT}',
    '[{"daysAfterDue": 7, "templateKey": "first"}, {"daysAfterDue": 21, "templateKey": "final", "final": true}]'::jsonb);
  v_invoice := (better_supabase.issue_invoice((better_supabase.create_invoice('${TENANT}', '{"title": "Late", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid, current_date - 60, current_date - 30) ->> 'id')::uuid;

  -- Thirty days overdue, past both levels: the first run sends the first one.
  if better_supabase.run_invoice_dunning('${TENANT}') <> 1 then
    raise exception 'the first run moved nothing';
  end if;
  v_level := (select dunning_level from better_supabase.invoices where id = v_invoice);
  if v_level <> 1 then
    raise exception 'the first run skipped to level %', v_level;
  end if;

  -- The final reminder waits 14 days, the gap between the levels.
  if better_supabase.run_invoice_dunning('${TENANT}', current_date + 13) <> 0 then
    raise exception 'the final reminder came before the gap';
  end if;
  v_count := better_supabase.run_invoice_dunning('${TENANT}', current_date + 14);
  if v_count <> 1
    or (select dunning_level from better_supabase.invoices where id = v_invoice) <> 2 then
    raise exception 'the final reminder did not follow the gap: % %', v_count, (select dunning_level from better_supabase.invoices where id = v_invoice);
  end if;
  if (select count(*) from better_supabase.outbox_events e where e.type = 'invoice.dunning_escalated' and e.payload ->> 'invoiceId' = v_invoice::text) <> 2 then
    raise exception 'expected one event per level';
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
