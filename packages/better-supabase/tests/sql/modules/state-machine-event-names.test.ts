import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const INSTALLED = ["outbox", "webhooks", "automations", "state-machine"];

const machine = (table: string) => ({
  table: `public.${table}`,
  column: "status",
  initial: "open",
  transitions: { open: ["done"] },
});

const modules: AnyBlocksConfig = {
  "state-machine": {
    options: { machines: { deal: machine("deals"), quote: machine("quotes") } },
  },
};

const step = (config: AnyBlocksConfig = modules): string =>
  upgradePlan(
    INSTALLED.map((module) => ({
      module,
      version: module === "state-machine" ? 4 : 99,
    })),
    { modules: config },
  )
    .find((plan) => plan.module === "state-machine")
    ?.steps.map((each) => each.sql)
    .join("\n") ?? "";

const ROLES = `create schema if not exists vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text, secret text);
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.deals (id uuid primary key default gen_random_uuid(), status text not null default 'open');
create table public.quotes (id uuid primary key default gen_random_uuid(), status text not null default 'open');`;

// As version 4 stored them, with one row of each kind that must not change.
const BEFORE = `
insert into better_supabase.automations (tenant_id, name, trigger, subject_type, conditions, actions) values
  ('${TENANT}', 'deal', 'status.changed', 'deal', '{}', '[{"type": "notify"}]'),
  ('${TENANT}', 'paused', 'status.paused', 'quote', '{}', '[{"type": "notify"}]'),
  ('${TENANT}', 'unmachined', 'status.changed', 'task', '{}', '[{"type": "notify"}]'),
  ('${TENANT}', 'other', 'deal.won', 'deal', '{}', '[{"type": "notify"}]');
insert into better_supabase.webhook_endpoints (tenant_id, name, url, event_types) values
  ('${TENANT}', 'a', 'https://a.example.com', '{status.changed,deal.won}'),
  ('${TENANT}', 'b', 'https://b.example.com', '{status.*}'),
  ('${TENANT}', 'c', 'https://c.example.com', '{deal.won}'),
  ('${TENANT}', 'd', 'https://d.example.com', '{*}');`;

const AFTER = `
do $$
declare
  v_rules text := (select string_agg(r.name || '=' || r.trigger, ' ' order by r.name) from better_supabase.automations r);
  v_types text := (select string_agg(array_to_string(e.event_types, ','), ' ' order by e.url) from better_supabase.webhook_endpoints e);
begin
  if v_rules <> 'deal=deal.status_changed other=deal.won paused=quote.status_paused unmachined=status.changed' then
    raise exception 'rules: %', v_rules;
  end if;
  if v_types <> 'deal.status_changed,deal.won,quote.status_changed '
    || 'deal.status_changed,deal.status_flagged,deal.status_paused,deal.status_resumed,quote.status_changed,quote.status_flagged,quote.status_paused,quote.status_resumed '
    || 'deal.won *' then
    raise exception 'endpoints: %', v_types;
  end if;
end;
$$;`;

describe("the state-machine upgrade from 4", { timeout: 60_000 }, () => {
  it("renames the events stored automations and webhook endpoints name, and can run twice", async () => {
    const files = renderBlocks(INSTALLED, { modules });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [BEFORE, step(), AFTER, step(), AFTER],
    });

    expect(stack.url).not.toBe("");
  });

  it("has nothing to run without machines", () => {
    expect(step({}).trim()).toBe("");
  });

  it("says what an app changes by hand", () => {
    const [plan] = upgradePlan([{ module: "state-machine", version: 4 }], {
      modules,
    });

    expect(plan?.steps[0]?.description).toContain(
      "A stored workflow definition with an event trigger keeps the old name",
    );
  });
});
