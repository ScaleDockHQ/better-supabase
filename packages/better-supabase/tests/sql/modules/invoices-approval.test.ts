import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select scope_id = '${TENANT}'::uuid and auth.uid() in ('${ALICE}'::uuid, '${BOB}'::uuid)
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$
  select '${TENANT}'::uuid where auth.uid() in ('${ALICE}'::uuid, '${BOB}'::uuid)
$$;
grant usage on schema auth to authenticated;
`;

const asUser = (user: string): string => `
  perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

async function run(
  layout: Parameters<typeof renderBlocks>[1],
  check: string,
): Promise<void> {
  const files = renderBlocks(["outbox", "approvals", "invoices"], layout);

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      `create or replace function public.never_require_bill_approval(tenant uuid, invoice uuid)
       returns boolean language sql stable as $$ select false $$;`,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      ALLOW,
      `insert into auth.users (id, email) values
        ('${ALICE}', 'alice@example.com'),
        ('${BOB}', 'bob@example.com')
       on conflict do nothing;`,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("purchase invoice approvals", () => {
  it("removes legacy approval tables and functions from generated SQL", () => {
    const sql = renderBlocks(["outbox", "approvals", "invoices"], {
      modules: { invoices: { options: { standaloneApprovals: true } } },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(sql).not.toContain("invoice_approval_levels");
    expect(sql).not.toContain("invoice_approvals");
    expect(sql).not.toContain("set_invoice_approval_levels");
    expect(sql).not.toContain("list_invoice_approval_levels");
    expect(sql).not.toContain("approve_purchase_invoice");
    expect(sql).not.toContain("purchase_invoice_approval_status");
    expect(sql).not.toContain("purchase_invoice_approval_statuses");
    expect(sql).not.toContain("'invoice.approved'");

    expect(sql).toContain("submit_purchase_invoice");
    expect(sql).toContain("withdraw_purchase_invoice");
    expect(sql).toContain("purchase_invoice_approval_decided");
    expect(sql).toContain("purchase_invoice.submitted");
    expect(sql).toContain("purchase_invoice.approved");
    expect(sql).toContain("purchase_invoice.rejected");
    expect(sql).toContain("purchase_invoice.withdrawn");
  });

  it("enforces locked drafts, preview/filing parity with tenant rules, self-decision guard, rejection, withdrawal and single issuance", async () => {
    await expect(
      run(
        {
          modules: {
            approvals: {
              options: {
                externalApprovers: true,
                tenantPolicies: true,
                conditions: "payload",
              },
            },
            invoices: {
              options: {
                standaloneApprovals: true,
                approvalRequired: "public.never_require_bill_approval",
              },
            },
          },
        },
        `
do $$
declare
  v_sales uuid;
  v_bill uuid;
  v_preview jsonb;
  v_submitted jsonb;
  v_withdrawn jsonb;
  v_approval_id uuid;
  v_failed boolean;
begin
  ${asUser(ALICE)}

  -- Sales invoices still issue directly even when purchase approvals are on.
  v_sales := (better_supabase.create_invoice('${TENANT}',
    '{"title": "Customer Sale", "currency": "EUR"}'::jsonb,
    '[{"description": "Consulting", "quantity": 1, "unitAmount": "5000"}]'::jsonb) ->> 'id')::uuid;
  if (better_supabase.issue_invoice(v_sales, date '2026-10-01') ->> 'status') <> 'issued' then
    raise exception 'sales invoice did not issue directly';
  end if;

  -- Add an organization-wide tenant policy with a numeric threshold on the
  -- string-encoded minor-unit amount and a named-user UUID approver (Bob).
  perform better_supabase.upsert_approval_policy('${TENANT}', jsonb_build_object(
    'subjectType', 'purchase_invoice',
    'action', 'approve',
    'name', 'Bills >= 100 EUR',
    'priority', 10,
    'conditions', jsonb_build_object(
      'type', 'group',
      'combinator', 'and',
      'rules', jsonb_build_array(
        jsonb_build_object('type', 'rule', 'path', jsonb_build_array('amount'), 'operator', 'gte', 'value', 10000),
        jsonb_build_object('type', 'rule', 'path', jsonb_build_array('currency'), 'operator', 'eq', 'value', 'EUR')
      )
    ),
    'steps', jsonb_build_array(
      jsonb_build_object('approvers', jsonb_build_object('users', jsonb_build_array('${BOB}')))
    )
  ));

  -- Create a purchase draft of 12100 minor units (above the 10000 threshold).
  v_bill := (better_supabase.create_invoice('${TENANT}',
    '{"title": "Supplier Bill", "direction": "purchase", "currency": "EUR"}'::jsonb,
    '[{"description": "Hardware", "quantity": 1, "unitAmount": "12100"}]'::jsonb) ->> 'id')::uuid;

  -- Direct issue_invoice is refused for purchase invoices when approvals are on.
  v_failed := false;
  begin
    perform better_supabase.issue_invoice(v_bill, date '2026-10-05');
  exception when sqlstate '55000' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'direct issue_invoice was allowed on a purchase bill';
  end if;

  -- Preview via approval_requirement matches the tenant policy.
  v_preview := better_supabase.approval_requirement('${TENANT}', 'purchase_invoice', 'approve',
    jsonb_build_object('amount', '12100', 'currency', 'EUR', 'partyId', null, 'legalEntityId', null, 'purchaseOrderId', null, 'issuedOn', '2026-10-05'));
  if jsonb_array_length(v_preview -> 'policies') <> 1
    or v_preview ->> 'mode' <> 'authorize' then
    raise exception 'preview did not match tenant policy: %', v_preview;
  end if;

  -- Submit the purchase draft: locks the draft and opens the approval request.
  v_submitted := better_supabase.submit_purchase_invoice(v_bill, date '2026-10-05', date '2026-11-04');
  v_approval_id := (v_submitted ->> 'approval_id')::uuid;
  if v_approval_id is null or v_submitted ->> 'status' <> 'draft' then
    raise exception 'submit did not lock draft with an approval request: %', v_submitted;
  end if;

  -- Editing or deleting a locked draft is refused.
  v_failed := false;
  begin
    perform better_supabase.update_invoice(v_bill, '{"title": "Tampered"}'::jsonb);
  exception when sqlstate '55000' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'locked draft accepted update_invoice';
  end if;

  -- Submitter withdrawal cancels the request and unlocks the draft.
  v_withdrawn := better_supabase.withdraw_purchase_invoice(v_bill);
  if v_withdrawn ->> 'approval_id' is not null then
    raise exception 'withdraw did not clear approval_id: %', v_withdrawn;
  end if;
  if (select count(*) from better_supabase.outbox_events e where e.type = 'purchase_invoice.withdrawn') <> 1 then
    raise exception 'purchase_invoice.withdrawn was not emitted';
  end if;

  -- Draft is editable again after withdrawal, then resubmitted.
  perform better_supabase.update_invoice(v_bill, '{"title": "Supplier Bill v2"}'::jsonb);
  v_submitted := better_supabase.submit_purchase_invoice(v_bill, date '2026-10-05', date '2026-11-04');
  v_approval_id := (v_submitted ->> 'approval_id')::uuid;

  -- Bob rejects without a note -> refused (rejection reason is required).
  ${asUser(BOB)}
  v_failed := false;
  begin
    perform better_supabase.decide_approval(v_approval_id, 'rejected', null);
  exception when sqlstate '22023' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'rejection without a reason was accepted';
  end if;

  -- Bob rejects with a reason -> unlocks the draft and records rejection_reason.
  perform better_supabase.decide_approval(v_approval_id, 'rejected', 'Missing PO reference');
  if (select rejection_reason from better_supabase.invoices where id = v_bill) <> 'Missing PO reference'
    or (select approval_id from better_supabase.invoices where id = v_bill) is not null then
    raise exception 'rejection did not unlock draft or store reason';
  end if;
  if (select count(*) from better_supabase.outbox_events e where e.type = 'purchase_invoice.rejected') <> 1 then
    raise exception 'purchase_invoice.rejected was not emitted';
  end if;

  -- Alice edits and resubmits; Alice cannot approve her own submission.
  ${asUser(ALICE)}
  perform better_supabase.update_invoice(v_bill, '{"title": "Supplier Bill v3"}'::jsonb);
  v_submitted := better_supabase.submit_purchase_invoice(v_bill, date '2026-10-05', date '2026-11-04');
  v_approval_id := (v_submitted ->> 'approval_id')::uuid;

  v_failed := false;
  begin
    perform better_supabase.decide_approval(v_approval_id, 'approved', 'self');
  exception when sqlstate '42501' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'submitter was allowed to approve own purchase bill';
  end if;

  -- Bob approves -> issues the bill once with numbering and emits purchase_invoice.approved.
  ${asUser(BOB)}
  perform better_supabase.decide_approval(v_approval_id, 'approved', 'Looks good');
  if (select status from better_supabase.invoices where id = v_bill) <> 'issued'
    or (select identifier from better_supabase.invoices where id = v_bill) is null then
    raise exception 'approval did not issue and number the bill';
  end if;
  if (select count(*) from better_supabase.outbox_events e where e.type = 'purchase_invoice.approved') <> 1
    or (select count(*) from better_supabase.outbox_events e where e.type = 'invoice.issued') <> 2 then
    raise exception 'expected 1 purchase_invoice.approved and 2 invoice.issued events';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("validates standaloneApprovals prerequisites and policy rules", () => {
    expect(() =>
      renderBlocks(["invoices"], {
        modules: { invoices: { options: { approvalRequired: "app.check" } } },
      }),
    ).toThrow("approvalRequired needs standaloneApprovals");

    expect(() =>
      renderBlocks(["invoices"], {
        modules: { invoices: { options: { standaloneApprovals: true } } },
      }),
    ).toThrow("standaloneApprovals needs the approvals block");

    expect(() =>
      renderBlocks(["approvals", "invoices"], {
        modules: {
          invoices: {
            columns: { invoices: { direction: null } },
            options: { standaloneApprovals: true },
          },
        },
      }),
    ).toThrow("standaloneApprovals needs columns.invoices.direction");

    expect(() =>
      renderBlocks(["approvals", "invoices"], {
        modules: {
          invoices: {
            columns: { invoices: { approval: null } },
            options: { standaloneApprovals: true },
          },
        },
      }),
    ).toThrow("standaloneApprovals needs columns.invoices.approval");

    expect(() =>
      renderBlocks(["approvals", "invoices"], {
        modules: {
          invoices: {
            options: {
              standaloneApprovals: true,
              policy: {
                steps: [{ approvers: { permission: "invoices.approve" } }],
                run: { transition: "issued" },
              },
            },
          },
        },
      }),
    ).toThrow("policy.run is not allowed");
  });

  it("renders effective approval policy SQL across tenant, platform, and condition modes", () => {
    const noTenant = renderBlocks(["approvals"], {
      modules: { approvals: { options: { tenantPolicies: false } } },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(noTenant).toContain("tenant policies are off");

    const platformPayload = renderBlocks(["approvals", "invoices"], {
      modules: {
        approvals: {
          options: {
            tenantPolicies: true,
            platformPolicies: true,
            conditions: "payload",
          },
        },
        invoices: { options: { standaloneApprovals: true } },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(platformPayload).toContain(
      "Platform policies (no tenant) come first",
    );
    expect(platformPayload).toContain("approval_condition");

    const automationsMode = renderBlocks(["approvals", "automations"], {
      modules: {
        approvals: {
          options: {
            tenantPolicies: true,
            platformPolicies: false,
            conditions: "rules",
          },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(automationsMode).toContain("rule_field_map");
    expect(automationsMode).toContain("rule_matches");

    const noAutomations = renderBlocks(["approvals"], {
      modules: {
        approvals: {
          options: {
            tenantPolicies: true,
            platformPolicies: false,
            conditions: "rules",
          },
        },
      },
    })
      .map((file) => file.contents)
      .join("\n");

    expect(noAutomations).not.toContain("rule_matches");
    expect(noAutomations).toContain("return null;");
  });
});
