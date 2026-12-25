import { beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { machineStates } from "../../src/sql/machines.ts";
import { moduleContext } from "../../src/sql/module-context.ts";
import { SQL_MODULES, resolveBlocks } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { liteStack } from "../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

/**
 * The options that change which statuses a function that writes a status column
 * names, and those functions. The SQL alone can't prove which moves a function
 * makes, so `MOVES` below runs the functions of each option for real: add the
 * calls there when an option joins this list.
 *
 * Not seen: an option that is neither true nor false or that needs another one,
 * an option of one block that changes a function of another, and a move of a
 * function no option changes, which the database tests make.
 */
const WRITERS: Readonly<Record<string, readonly string[]>> = {
  "inventory.closedStatus": ["close_purchase_order"],
  "inventory.overReceipt": ["receive_purchase_order"],
  "invoices.creditedStatus": [
    "allocate_payment",
    "apply_party_credit",
    "create_invoice_charge",
    "delete_invoice_charge",
    "issue_invoice",
    "recompute_invoice_status",
    "record_invoice_payment",
    "release_invoice_overpayment",
    "reverse_invoice_payment",
    "unallocate_payment",
    "void_invoice",
  ],
  "invoices.paymentsAfterWriteOff": [
    "recompute_invoice_status",
    "record_invoice_payment",
  ],
  "invoices.standaloneApprovals": ["issue_invoice_row"],
  "quotes.resend": ["send_quote"],
  "quotes.workingCopy": [
    "decide_quote",
    "respond_to_portal_quote",
    "respond_to_quote",
    "revise_quote",
    "send_quote",
  ],
};

const FUNCTION = /create or replace function ([\w."]+)\([\s\S]*?\n\$\$;/g;

const escaped = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/** The statuses each function that writes a machine's column names. */
function writers(
  block: string,
  options: Readonly<Record<string, unknown>>,
): ReadonlyMap<string, string> {
  const module = SQL_MODULES[block];
  const found = new Map<string, string>();

  if (module === undefined) {
    return found;
  }

  const layout: BlockSqlLayout = { modules: { [block]: { options } } };
  const ctx = moduleContext(block, layout, Object.keys(SQL_MODULES));
  const sql = module.build(ctx, layout);

  for (const machine of module.machines ?? []) {
    const column = ctx.col(machine.table, machine.column ?? "status");

    const writes = new RegExp(
      `update ${escaped(ctx.table(machine.table))}[^;]*[ ,(]${escaped(column)} = `,
    );

    for (const [body, name] of sql.matchAll(FUNCTION)) {
      if (writes.test(body)) {
        const states = [...body.matchAll(/'(\w+)'/g)]
          .map((match) => match[1] ?? "")
          .filter((state) => machine.states.includes(state));

        found.set(
          name?.split(".").at(-1)?.replaceAll('"', "") ?? "",
          states.toSorted().join(" "),
        );
      }
    }
  }

  return found;
}

/** The functions of a block whose statuses an option changes. */
function changedWriters(
  block: string,
  plain: ReadonlyMap<string, string>,
  option: string,
): readonly string[] {
  const changed = [true, false].flatMap((value) => {
    try {
      const got = writers(block, { [option]: value });

      return [...got.keys()].filter(
        (name) => plain.get(name) !== got.get(name),
      );
    } catch {
      // Not a boolean option, or one that needs another.
      return [];
    }
  });

  return [...new Set(changed)].toSorted();
}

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
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex') $$;
`;

/**
 * Runs `p_call` on a new record (`p_make`) put in each state of its machine,
 * with the triggers off while it is put there, and keeps where the record ended
 * or the hint of the refusal. `p_prepare` sets what the state needs to be
 * true.
 */
const TRY = `
create table public.made (machine text, writer text, "from" text, "to" text, hint text);
grant select on public.made to service_role;
create function public.try_writer(p_machine text, p_table regclass, p_make text, p_prepare text, p_writer text, p_call text, p_states text[])
returns void
language plpgsql
as $$
declare
  v_state text;
  v_id uuid;
  v_to text;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  foreach v_state in array p_states loop
    v_hint := null;
    execute p_make into v_id using v_state;
    set local session_replication_role = replica;
    execute format('update %s set status = $1 where id = $2', p_table) using v_state, v_id;
    execute p_prepare using v_id, v_state;
    set local session_replication_role = origin;
    begin
      execute p_call using v_id;
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_hint := coalesce(nullif(v_hint, ''), sqlerrm);
    end;
    execute format('select status from %s where id = $1', p_table) into v_to using v_id;
    insert into public.made values (p_machine, p_writer, v_state, v_to, v_hint);
  end loop;
end;
$$;
`;

/** A draft for the state `draft`, else an invoice that was issued. */
const INVOICE = `with i as (select (better_supabase.create_invoice('${TENANT}', '{"title": "Work", "currency": "EUR"}'::jsonb, '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid as id)
  select case when $1 = 'draft' then i.id else (better_supabase.issue_invoice(i.id, current_date) ->> 'id')::uuid end from i`;

const QUOTE = `select (better_supabase.create_quote('${TENANT}', '{"title": "Offer", "currency": "EUR"}'::jsonb, '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid`;

const PURCHASE = `with v as (select better_supabase.upsert_variant((better_supabase.upsert_product('${TENANT}', null, 'Chair', 'chair-' || gen_random_uuid(), null, 'physical', null) ->> 'id')::uuid, null, 'C-' || gen_random_uuid(), null, 'Chair', null, null, true, false, null) ->> 'id' as id),
  l as (select (better_supabase.upsert_location('${TENANT}', null, 'L-' || gen_random_uuid(), 'Dock', null, null) ->> 'id')::uuid as id)
  select (better_supabase.upsert_purchase_order('${TENANT}', null, l.id, 'company', 'c1', 'EUR', null, jsonb_build_array(jsonb_build_object('variantId', v.id, 'quantity', 2, 'unitCost', '100')), null) ->> 'id')::uuid from v, l`;

const pay = (amount: number): string =>
  `select better_supabase.record_invoice_payment($1, ${amount}, 'EUR', now(), 'bank', gen_random_uuid()::text)`;

const credited = (amount: number): string =>
  `select better_supabase.issue_invoice((better_supabase.credit_invoice($1, '[{"description": "Credit", "quantity": 1, "unitAmount": "${amount}"}]'::jsonb, 'credit') ->> 'id')::uuid, current_date)`;

const receive = (quantity: number): string =>
  `select better_supabase.receive_purchase_order($1, (select jsonb_agg(jsonb_build_object('lineId', x.id, 'quantity', ${quantity})) from better_supabase.purchase_order_lines x where x.purchase_order_id = $1))`;

/** Pays a whole invoice and takes the payment back. */
const REVERSE = `
create function public.pay_and_reverse(p_invoice uuid)
returns void
language plpgsql
as $$
begin
  perform better_supabase.record_invoice_payment(p_invoice, 10000, 'EUR', now(), 'bank', gen_random_uuid()::text);
  perform better_supabase.reverse_invoice_payment(x.id) from better_supabase.ledger_transactions x
  where x.reference_type = 'invoices' and x.metadata ->> 'invoiceId' = p_invoice::text and x.metadata ->> 'method' = 'bank';
end;
$$;
`;

const voided = `with c as materialized (${credited(10_000).replace(" current_date)", " current_date) as note")})
  select better_supabase.void_invoice((c.note ->> 'id')::uuid, 'wrong invoice') from c`;

interface Writer {
  readonly machine: string;
  readonly block: string;
  readonly make: string;
  readonly prepare: string;
  readonly name: string;
  readonly call: string;
}

const writer = (
  block: string,
  machine: string,
  make: string,
  calls: Readonly<Record<string, string>>,
  prepare = "select $1, $2",
): readonly Writer[] =>
  Object.entries(calls).map(([name, call]) => ({
    block,
    machine,
    make,
    prepare,
    name,
    call,
  }));

const MOVES: readonly Writer[] = [
  ...writer("quotes", "quote", QUOTE, {
    send: "select better_supabase.send_quote($1)",
    revise: "select better_supabase.revise_quote($1)",
    withdraw: "select better_supabase.withdraw_quote($1)",
    accept: "select better_supabase.decide_quote($1, 'accepted', null, 'Cleo')",
    reject: "select better_supabase.decide_quote($1, 'rejected', null, 'Cleo')",
    "request changes":
      "select better_supabase.decide_quote($1, 'changes_requested', null, 'Cleo')",
  }),
  ...writer(
    "inventory",
    "purchase_order",
    PURCHASE,
    {
      close: "select better_supabase.close_purchase_order($1)",
      "receive a part": receive(1),
      "receive too much": receive(5),
    },
    "update better_supabase.purchase_order_lines set quantity_received = quantity_ordered where purchase_order_id = $1 and $2 = 'received'",
  ),
  ...writer("invoices", "invoice", INVOICE, {
    issue: "select better_supabase.issue_invoice($1, current_date)",
    recompute: "select better_supabase.recompute_invoice_status($1)",
    "pay a part": pay(4000),
    "pay in full": pay(10_000),
    "reverse a payment": "select public.pay_and_reverse($1)",
    "void a credit note": voided,
    "credit a part": credited(4000),
    "credit in full": credited(10_000),
    charge:
      "select better_supabase.create_invoice_charge($1, 500, 'EUR', 'Reminder')",
  }),
];

type Options = Readonly<
  Record<"quotes" | "invoices" | "inventory", Readonly<Record<string, true>>>
>;

/**
 * Each option on its own in its block, then all of them, and a move only those
 * options make. Options of different blocks don't meet, so they share a run.
 */
const RUNS: readonly {
  readonly name: string;
  readonly options: Options;
  readonly makes: readonly string[];
}[] = [
  {
    name: "no options",
    options: { quotes: {}, invoices: {}, inventory: {} },
    makes: [
      "quote: send: draft to sent",
      "invoice: pay in full: issued to paid",
    ],
  },
  {
    name: "workingCopy, creditedStatus and closedStatus",
    options: {
      quotes: { workingCopy: true },
      invoices: { creditedStatus: true },
      inventory: { closedStatus: true },
    },
    makes: [
      "invoice: credit in full: issued to credited",
      "purchase_order: close: received to closed",
      "quote: send: viewed to sent",
    ],
  },
  {
    name: "resend, paymentsAfterWriteOff and overReceipt",
    options: {
      quotes: { resend: true },
      invoices: { paymentsAfterWriteOff: true },
      inventory: { overReceipt: true },
    },
    makes: [
      "invoice: pay in full: uncollectible to paid",
      "purchase_order: receive too much: ordered to received",
      "quote: send: expired to sent",
    ],
  },
  {
    name: "every option",
    options: {
      quotes: { workingCopy: true, resend: true },
      invoices: { creditedStatus: true, paymentsAfterWriteOff: true },
      inventory: { closedStatus: true, overReceipt: true },
    },
    makes: ["invoice: credit in full: partially_paid to credited"],
  },
];

const literal = (text: string): string => `'${text.replaceAll("'", "''")}'`;

interface Made {
  readonly machine: string;
  readonly writer: string;
  readonly from: string;
  readonly to: string;
  readonly hint: string | null;
}

/** Lite migrates and seeds PGlite in process; each run boots a database. */
const BOOT = { timeout: 180_000 };

/** Where each function of `MOVES` took a record from each state. */
async function tryWriters(options: Options): Promise<readonly Made[]> {
  const layout: BlockSqlLayout = {
    modules: {
      // PGlite has no pgmq.
      queue: { options: { backend: "table" } },
      quotes: { options: options.quotes },
      invoices: { options: options.invoices },
      inventory: { options: options.inventory },
    },
  };

  const names = resolveBlocks(["quotes", "invoices", "inventory"], layout).map(
    ({ name }) => name,
  );

  const files = renderBlocks(names, layout);

  const sql = (kind: string): string[] =>
    files.filter((file) => file.kind === kind).map((file) => file.contents);

  const calls = MOVES.flatMap((each) => {
    const ctx = moduleContext(each.block, layout, names);
    const machines = SQL_MODULES[each.block]?.machines ?? [];
    const machine = machines.find(({ entity }) => entity === each.machine);

    if (
      machine === undefined ||
      (each.name === "close" && options.inventory["closedStatus"] !== true)
    ) {
      return [];
    }

    const states = machineStates(ctx, machines, machine.table);

    return [
      `select public.try_writer(${[each.machine, ctx.table(machine.table), each.make, each.prepare, each.name, each.call].map(literal).join(", ")}, array[${states.map(literal).join(", ")}]);`,
    ];
  });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [ROLES, ...sql("schema")],
    seed: [...sql("data"), TRY, REVERSE, ...calls],
  });

  const { data } = await stack.admin.from("made").select().throwOnError();

  return data as Made[];
}

describe("the functions that write a declared status", BOOT, () => {
  it("names other statuses only under the options this test knows", () => {
    const found = Object.values(SQL_MODULES)
      .filter((module) => (module.machines ?? []).length > 0)
      .flatMap((module) => {
        const plain = writers(module.name, {});

        return (module.names?.options ?? []).flatMap((option) => {
          const changed = changedWriters(module.name, plain, option);

          return changed.length === 0
            ? []
            : [[`${module.name}.${option}`, changed] as const];
        });
      });

    expect(Object.fromEntries(found)).toEqual(WRITERS);
  });

  describe.each(RUNS)("with $name", ({ options, makes }) => {
    let made: readonly Made[] = [];

    beforeAll(async () => {
      made = await tryWriters(options);
    }, BOOT.timeout);

    const line = (each: Made): string =>
      `${each.machine}: ${each.writer}: ${each.from} to ${each.to}`;

    it("makes no move its machine doesn't declare", () => {
      expect(
        made
          .filter((each) => each.hint === "STATE_TRANSITION_INVALID")
          .map(line),
      ).toEqual([]);
    });

    it("makes the moves of the options", () => {
      expect(made.filter((each) => each.from !== each.to).map(line)).toEqual(
        expect.arrayContaining([...makes]),
      );
    });
  });
});
