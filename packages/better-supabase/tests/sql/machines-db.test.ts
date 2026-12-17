import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlockMachine } from "../../src/sql/machines.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";
import type { LiteStack } from "../../src/testing/lite.ts";

import { machineEdges } from "../../src/sql/machines.ts";
import { moduleContext } from "../../src/sql/module-context.ts";
import { SQL_MODULES, resolveBlocks } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { liteStack } from "../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.digest(data bytea, type text) returns bytea
language sql immutable as $$ select sha256(data) $$;
`;

/**
 * The caller holds every permission unless `test.can` is `false`. A Supabase
 * project grants the `auth` schema to its client roles; Lite doesn't.
 */
const CAN = `
grant usage on schema auth to authenticated;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select coalesce(nullif(current_setting('test.can', true), ''), 'true')::boolean $$;
`;

const CLAIMS = {
  service: { role: "service_role" },
  person: { role: "authenticated", sub: ALICE },
  agent: { role: "authenticated", sub: ALICE, act: { sub: "agent" } },
  client: { role: "authenticated", sub: ALICE, client_id: "oauth-client" },
} as const;

/**
 * The ways to change a status: `function` runs as a block's definer function
 * does, `update` is the client role's own update on a table the app granted.
 */
const ROUTES = [
  { name: "service", claims: CLAIMS.service, via: "function", can: true },
  { name: "person", claims: CLAIMS.person, via: "function", can: true },
  { name: "agent", claims: CLAIMS.agent, via: "function", can: true },
  { name: "client", claims: CLAIMS.client, via: "function", can: true },
  { name: "person update", claims: CLAIMS.person, via: "update", can: true },
  { name: "agent update", claims: CLAIMS.agent, via: "update", can: true },
  { name: "refused update", claims: CLAIMS.person, via: "update", can: false },
] as const;

type Route = (typeof ROUTES)[number];

/**
 * Makes each move of `p_pairs` by each route on a copy of the table that has
 * the status triggers of the real one and none of its keys, so a row needs no
 * order or invoice around it, and notes the hint each ended with.
 */
const TRY_MOVES = `
create table public.machine_moves (machine text, route text, "from" text, "to" text, hint text, transition text);
create table public.machine_triggers (machine text, name text, enabled text);

create function public.try_moves(p_machine text, p_table regclass, p_column text, p_pairs jsonb, p_routes jsonb)
returns void
language plpgsql
as $$
declare
  v_column record;
  v_trigger record;
  v_pair jsonb;
  v_route jsonb;
  v_hint text;
  v_id text;
  v_transition text;
begin
  execute format('create table public.machine_copy (like %s including defaults)', p_table);
  for v_column in
    select a.attname from pg_attribute a
    where a.attrelid = 'public.machine_copy'::regclass and a.attnum > 0 and a.attnotnull
  loop
    execute format('alter table public.machine_copy alter column %I drop not null', v_column.attname);
  end loop;
  grant all on public.machine_copy to authenticated;
  for v_trigger in
    select t.tgname, t.tgenabled, pg_get_triggerdef(t.oid) as def from pg_trigger t
    where t.tgrelid = p_table and not t.tgisinternal and t.tgname ~ ('^bsb_' || p_machine || '_' || p_column || '_(guard|insert_guard|record)$')
  loop
    insert into public.machine_triggers values (p_machine, v_trigger.tgname, v_trigger.tgenabled);
    execute regexp_replace(v_trigger.def, ' ON [^ ]+ ', ' ON public.machine_copy ');
  end loop;
  for v_pair in select e from jsonb_array_elements(p_pairs) e loop
    for v_route in select e from jsonb_array_elements(p_routes) e loop
      perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
      v_id := gen_random_uuid()::text;
      execute format('insert into public.machine_copy (id, tenant_id, %I) values ($1::uuid, $2, $3)', p_column)
        using v_id, '${TENANT}'::uuid, v_pair ->> 0;
      perform set_config('request.jwt.claims', (v_route -> 'claims')::text, true);
      perform set_config('test.can', v_route ->> 'can', true);
      v_hint := null;
      begin
        if v_route ->> 'via' = 'update' then
          set local role authenticated;
        end if;
        execute format('update public.machine_copy set %I = $1 where id = $2::uuid', p_column) using v_pair ->> 1, v_id;
      exception when others then
        get stacked diagnostics v_hint = pg_exception_hint;
        v_hint := coalesce(nullif(v_hint, ''), sqlerrm);
      end;
      reset role;
      select o.payload ->> 'transition' into v_transition from better_supabase.outbox_events o
      where o.type = p_machine || '.status_changed' and o.payload ->> 'id' = v_id;
      insert into public.machine_moves values (p_machine, v_route ->> 'name', v_pair ->> 0, v_pair ->> 1, v_hint, v_transition);
    end loop;
  end loop;
  drop table public.machine_copy;
end;
$$;
`;

interface Declared {
  readonly block: string;
  readonly machine: BlockMachine;
}

/** The `state-machine` block's own tests cover the machines it runs. */
const DECLARED: readonly Declared[] = Object.values(SQL_MODULES).flatMap(
  ({ name, machines = [] }) =>
    machines
      .filter((machine) => machine.event !== "state-machine")
      .map((machine) => ({ block: name, machine })),
);

const LAYOUT: BlockSqlLayout = {
  // PGlite has neither pgmq nor btree_gist.
  modules: {
    queue: { options: { backend: "table" } },
    "time-entries": { options: { overlap: "allow" } },
    invoices: { options: { creditedStatus: true } },
    inventory: { options: { closedStatus: true } },
    quotes: { options: { workingCopy: true } },
  },
};

const BLOCKS = [
  ...new Set([
    ...DECLARED.map(({ block }) => block),
    "state-machine",
    "approvals",
    "automations",
    "outbox",
  ]),
];

const INSTALLED = resolveBlocks(BLOCKS, LAYOUT).map(({ name }) => name);

const tableOf = (block: string, logical: string): string =>
  moduleContext(block, LAYOUT, INSTALLED).table(logical);

const pairsOf = (machine: BlockMachine): readonly [string, string][] =>
  machine.states.flatMap((from) =>
    machine.states
      .filter((to) => to !== from)
      .map((to): [string, string] => [from, to]),
  );

/** The states no record reaches without a person. */
function decided(machine: BlockMachine): ReadonlySet<string> {
  const moves = Object.values(machine.transitions);

  return new Set(
    machine.states.filter(
      (state) =>
        !machine.initial.includes(state) &&
        moves.some((move) => move.to === state) &&
        moves.every((move) => move.to !== state || move.humanOnly === true),
    ),
  );
}

/** The refusal the declaration asks for, or `null` for an allowed move. */
function expected(
  machine: BlockMachine,
  route: Route,
  from: string,
  to: string,
): string | null {
  const move = machineEdges(machine).find(
    (edge) => edge.from === from && edge.to === to,
  )?.transition;

  const person = route.claims === CLAIMS.person;

  if (
    route.name !== "service" &&
    !person &&
    (move?.humanOnly === true ||
      (move === undefined && decided(machine).has(to)))
  ) {
    return "ACTOR_APPROVAL_FORBIDDEN";
  }

  if (move === undefined) {
    return "STATE_TRANSITION_INVALID";
  }

  const updates =
    route.can && move.permission !== undefined && move.approval === undefined;

  return route.via === "update" && !updates
    ? "STATE_TRANSITION_FORBIDDEN"
    : null;
}

const literal = (value: unknown): string =>
  `'${(typeof value === "string" ? value : JSON.stringify(value)).replaceAll("'", "''")}'`;

interface Move {
  readonly machine: string;
  readonly route: string;
  readonly from: string;
  readonly to: string;
  readonly hint: string | null;
  readonly transition: string | null;
}

/** Two rules on an invoice: one for every status change, one for `issue`. */
const RUN_RULES = `
insert into better_supabase.automations (tenant_id, subject_type, "trigger", name, conditions, enabled)
select '${TENANT}', 'invoice', t, t, '{"id":"root","type":"group","combinator":"and","rules":[]}'::jsonb, true
from unnest(array['invoice.status_changed', 'invoice.status_changed:issue']) t;
create table public.rule_runs (fired text, matched text);
insert into public.rule_runs
select t, (select string_agg(m -> 'rule' ->> 'name', ', ' order by m -> 'rule' ->> 'name')
  from jsonb_array_elements(better_supabase.run_rules('${TENANT}', 'invoice', t, 'i1', '{}'::jsonb)) m)
from unnest(array['invoice.status_changed', 'invoice.status_changed:issue', 'invoice.status_changed:void', 'invoice.issued']) t;
grant select on public.rule_runs to service_role;
`;

/** An install of `orders` version 6: payments hold `canceled`. */
const OLD_PAYMENTS = `
drop trigger "bsb_order_payment_status_guard" on better_supabase.order_payments;
drop trigger "bsb_order_payment_status_record" on better_supabase.order_payments;
alter table better_supabase.order_payments disable trigger all;
alter table better_supabase.order_payments drop constraint bsb_order_payments_status_check;
alter table better_supabase.order_payments add constraint bsb_order_payments_status_check
  check (status in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'canceled'));
-- A check of the app that names the old value and sorts before the block's.
alter table better_supabase.order_payments add constraint a_reference check (status <> 'canceled' or reference is not null);
insert into better_supabase.order_payments (tenant_id, order_id, provider, reference, status, currency, amount)
select '${TENANT}', gen_random_uuid(), 'stripe', s, s, 'EUR', 100
from unnest(array['succeeded', 'canceled', 'failed']) s;
alter table better_supabase.order_payments enable trigger all;
`;

const PAYMENTS_UPGRADE = ((): string => {
  const step = SQL_MODULES["orders"]?.upgrades?.find(({ from }) => from === 6);

  return step?.sql(moduleContext("orders", LAYOUT, INSTALLED)) ?? "";
})();

/** PGlite has no btree_gist, so a slot may overlap here. */
const GIST =
  /create extension if not exists "?btree_gist"?[^;]*;|,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/g;

const BOOT = { timeout: 180_000 };

describe("declared machines in Postgres", BOOT, () => {
  let stack: LiteStack;
  let moves: readonly Move[] = [];

  beforeAll(async () => {
    const files = renderBlocks(INSTALLED, LAYOUT);

    const sql = (kind: string): string[] =>
      files
        .filter((file) => file.kind === kind)
        .map((file) => file.contents.replaceAll(GIST, ""));

    stack = await liteStack({
      driver: "pglite",
      migrations: [ROLES, ...sql("schema")],
      seed: [
        ...sql("data"),
        CAN,
        TRY_MOVES,
        ...DECLARED.map(
          ({ block, machine }) =>
            `select public.try_moves(${literal(machine.entity)}, ${literal(tableOf(block, machine.table))}, ${literal(machine.column ?? "status")}, ${literal(pairsOf(machine))}, ${literal(ROUTES)});`,
        ),
        RUN_RULES,
        OLD_PAYMENTS,
        PAYMENTS_UPGRADE,
        // A second run finds nothing left to rename.
        PAYMENTS_UPGRADE,
        `create view public.upgraded_payments as
          select p.reference, p.status, (select pg_get_constraintdef(c.oid) from pg_constraint c
            where c.conname = 'bsb_order_payments_status_check' and c.conrelid = 'better_supabase.order_payments'::regclass) as checks
          from better_supabase.order_payments p;
        grant select on public.machine_moves, public.machine_triggers, public.upgraded_payments to service_role;`,
      ],
    });

    const pages: Move[] = [];

    for (const { machine } of DECLARED) {
      const { data } = await stack.admin
        .from("machine_moves")
        .select()
        .eq("machine", machine.entity)
        .limit(10_000)
        .throwOnError();

      pages.push(...(data as Move[]));
    }

    moves = pages;
  }, BOOT.timeout);

  afterAll(() => stack.close());

  it.each(DECLARED.map(({ machine }) => [machine.entity, machine] as const))(
    "%s makes the declared moves only, by every route",
    (entity, machine) => {
      const got = moves
        .filter((move) => move.machine === entity)
        .map(
          (move) =>
            `${move.route}: ${move.from} to ${move.to}: ${move.hint ?? "moved"}`,
        );

      const want = pairsOf(machine).flatMap(([from, to]) =>
        ROUTES.map(
          (route) =>
            `${route.name}: ${from} to ${to}: ${expected(machine, route, from, to) ?? "moved"}`,
        ),
      );

      expect(got.toSorted()).toEqual(want.toSorted());
    },
  );

  it("names the move in the event, unless the block records its own", () => {
    for (const { machine } of DECLARED) {
      const made = moves.filter(
        (move) => move.machine === machine.entity && move.hint === null,
      );

      const names = machineEdges(machine);

      for (const move of made) {
        expect(move.transition, `${machine.entity} ${move.from}`).toBe(
          machine.event === "block"
            ? null
            : names.find(
                (edge) => edge.from === move.from && edge.to === move.to,
              )?.name,
        );
      }
    }
  });

  it("has every guard on its table and enabled", async () => {
    const { data } = await stack.admin.from("machine_triggers").select();

    const triggers = (data ?? []) as { name: string; enabled: string }[];

    expect(triggers.every(({ enabled }) => enabled === "O")).toBe(true);

    const names = new Set(triggers.map(({ name }) => name));

    const guards = DECLARED.flatMap(({ machine }) => {
      const prefix = `bsb_${machine.entity}_${machine.column ?? "status"}`;

      return decided(machine).size > 0
        ? [`${prefix}_guard`, `${prefix}_insert_guard`]
        : [`${prefix}_guard`];
    });

    expect(guards.filter((name) => !names.has(name))).toEqual([]);
  });

  it("runs a rule for its named transition and one for every change", async () => {
    const { data } = await stack.admin
      .from("rule_runs")
      .select()
      .order("fired");

    expect(data).toEqual([
      { fired: "invoice.issued", matched: null },
      { fired: "invoice.status_changed", matched: "invoice.status_changed" },
      {
        fired: "invoice.status_changed:issue",
        matched: "invoice.status_changed, invoice.status_changed:issue",
      },
      {
        fired: "invoice.status_changed:void",
        matched: "invoice.status_changed",
      },
    ]);
  });

  it("renames the canceled payments of an older install and its check", async () => {
    const { data } = await stack.admin
      .from("upgraded_payments")
      .select()
      .order("reference");

    expect(data).toEqual([
      {
        reference: "canceled",
        status: "cancelled",
        checks: expect.stringMatching(/'cancelled'/),
      },
      { reference: "failed", status: "failed", checks: expect.any(String) },
      {
        reference: "succeeded",
        status: "succeeded",
        checks: expect.not.stringMatching(/'canceled'/),
      },
    ]);
  });
});
