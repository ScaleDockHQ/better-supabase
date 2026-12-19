import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const BLOCKS = ["catalog", "inventory", "outbox"];

const sqlOf = (layout: BlockSqlLayout = {}): string =>
  renderBlocks(BLOCKS, layout)
    .filter((file) => file.module === "inventory")
    .map((file) => file.contents)
    .join("\n");

/** The body of the function `name`, up to its closing `$$`. */
const bodyOf = (sql: string, name: string): string => {
  const start = sql.indexOf(`function "better_supabase"."${name}"(`);

  return start === -1 ? "" : sql.slice(start, sql.indexOf("$$;", start));
};

const ALL_OPTIONS: BlockSqlLayout = {
  modules: {
    inventory: {
      options: {
        uncheckedAllocations: true,
        releasedAllocations: "delete",
        transferBackorders: false,
        mergeTransfers: true,
      },
    },
  },
};

describe("allocation release and transfer options", () => {
  it("renders the defaults when the options repeat them", () => {
    expect(
      sqlOf({
        modules: {
          inventory: {
            options: {
              uncheckedAllocations: false,
              releasedAllocations: "keep",
              transferBackorders: true,
              mergeTransfers: false,
            },
          },
        },
      }),
    ).toBe(sqlOf());
  });

  it("adds the unchecked entry points for the service role only", () => {
    expect(sqlOf()).not.toContain("_unchecked");

    const sql = sqlOf(ALL_OPTIONS);

    for (const [name, args] of [
      ["release_allocation_unchecked", "uuid, numeric"],
      ["transfer_allocation_unchecked", "uuid, text, text, text, numeric"],
    ] as const) {
      const body = bodyOf(sql, name);

      expect(body).not.toBe("");
      expect(body).not.toContain("INVENTORY_FORBIDDEN");
      expect(sql).toContain(
        `revoke execute on function "better_supabase"."${name}"(${args}) from public, anon, authenticated;`,
      );
      expect(sql).toContain(
        `grant execute on function "better_supabase"."${name}"(${args}) to service_role;`,
      );
    }

    expect(bodyOf(sql, "release_allocation")).toContain("INVENTORY_FORBIDDEN");
  });

  it("deletes released rows only with releasedAllocations delete", () => {
    expect(sqlOf()).not.toMatch(
      /delete from "better_supabase"\."stock_allocations"/u,
    );
    expect(bodyOf(sqlOf(ALL_OPTIONS), "release_allocations")).toContain(
      `delete from "better_supabase"."stock_allocations" x where x."id" = v_row.id and x."status" = 'released';`,
    );
  });

  it("refuses an unknown releasedAllocations", () => {
    expect(() =>
      sqlOf({
        modules: { inventory: { options: { releasedAllocations: "drop" } } },
      }),
    ).toThrow(/releasedAllocations/u);
  });
});

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

/** The schema files of the blocks under `layout`, without btree_gist. */
const schemaOf = (layout: BlockSqlLayout, module?: string): string[] =>
  renderBlocks(BLOCKS, layout)
    .filter(
      (file) =>
        file.kind === "schema" &&
        (module === undefined || file.module === module),
    )
    .map((file) =>
      file.contents.replaceAll(
        /^create extension[^;]*btree_gist[^;]*;$/gimu,
        "",
      ),
    );

/** The statements of `sql`, split at a `;` that ends a line outside `$$`. */
const statementsOf = (sql: string): string[] => {
  const statements: string[] = [];
  let current = "";
  let quoted = false;

  for (const line of sql.split("\n")) {
    // Comments between statements, the file header's hash among them, are
    // left out so equal statements compare equal.
    if (current === "" && /^\s*(?:--.*)?$/u.test(line)) {
      continue;
    }

    current += `${line}\n`;

    if ((line.match(/\$\$/gu)?.length ?? 0) % 2 === 1) {
      quoted = !quoted;
    }

    if (!quoted && /;\s*$/u.test(line)) {
      statements.push(current.trim());
      current = "";
    }
  }

  return statements;
};

/**
 * The inventory statements that `layout` renders and the default options don't:
 * the functions the options add or change, and their grants.
 */
const changedStatements = (layout: BlockSqlLayout): string[] => {
  const defaults = new Set(
    statementsOf(schemaOf(DEFAULTS, "inventory").join("\n")),
  );

  const changed = statementsOf(schemaOf(layout, "inventory").join("\n")).filter(
    (statement) => !defaults.has(statement),
  );

  const other = changed.filter(
    (statement) =>
      !/^(?:create or replace function|revoke execute on function|grant execute on function) /u.test(
        statement,
      ),
  );

  // Options that change a table would need their own database.
  if (other.length > 0) {
    throw new Error(
      `the options change more than functions: ${other.join("\n")}`,
    );
  }

  return changed;
};

let connection: PgliteConnection | undefined;

/**
 * One database for both tests, booted with the default options. Each test runs
 * in a transaction that is rolled back; a test of other options first renders
 * the inventory module again under them, inside that transaction.
 */
async function runs(layout: BlockSqlLayout, check: string): Promise<void> {
  const driver = connection?.driver;

  if (!driver) {
    throw new Error("the database did not boot");
  }

  // The shared setup booted the blocks: their functions are there.
  expect(
    (
      await driver.query(
        "select count(*)::int as n from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'better_supabase' and p.proname = 'allocate_stock'",
      )
    ).rows,
  ).toEqual([{ n: 1 }]);

  await driver.exec("begin");

  try {
    await driver.exec(changedStatements(layout).join("\n"));
    await driver.exec(check);
  } finally {
    await driver.exec("rollback");
  }
}

const DEFAULTS: BlockSqlLayout = {};

/** Declarations and setup: a variant `v_variant` with 6 in stock at `v_here`. */
const SETUP = `declare
  v_product uuid;
  v_variant uuid;
  v_here uuid;
  v_id uuid;
  v_other uuid;
  v_row jsonb;
  v_failed boolean;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_here := (better_supabase.upsert_location('${TENANT}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  perform better_supabase.adjust_stock(v_variant, v_here, 6, 'receipt', null);`;

describe("allocation release and transfer in Postgres", BOOT, () => {
  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();
    await migrateLite(connection, [ROLES, ...schemaOf(DEFAULTS)]);

    for (const file of renderBlocks(BLOCKS, DEFAULTS).filter(
      (each) => each.kind === "data",
    )) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("keeps what a partly fulfilled allocation delivered", async () => {
    await runs(
      DEFAULTS,
      `do $$
${SETUP}
  -- 10 asked, 6 held, 4 on backorder; 3 delivered.
  v_id := (better_supabase.allocate_stock('${TENANT}', v_variant, v_here, 10, 'order', 'o-1', 'l-1') ->> 'id')::uuid;
  perform better_supabase.fulfill_allocation(v_id, 3);
  -- A partial release frees backorder first: 4 of backorder and 1 held.
  v_row := better_supabase.release_allocation(v_id, 5);
  if (v_row ->> 'quantity')::numeric <> 5 or (v_row ->> 'allocated')::numeric <> 2 or (v_row ->> 'backordered')::numeric <> 0 then
    raise exception 'partial release %', v_row;
  end if;
  -- Releasing the rest closes it as fulfilled with what it delivered.
  v_row := better_supabase.release_allocation(v_id);
  if v_row ->> 'status' <> 'fulfilled' or (v_row ->> 'quantity')::numeric <> 3 or (v_row ->> 'fulfilled')::numeric <> 3 then
    raise exception 'full release %', v_row;
  end if;
  -- So a cancelled shipment can still be put back.
  v_row := better_supabase.restore_allocation(v_id, 1);
  if v_row ->> 'status' <> 'open' then
    raise exception 'restore %', v_row;
  end if;
  -- A transfer leaves what was delivered with the old document.
  v_row := better_supabase.transfer_allocation(v_id, 'order', 'o-2', 'l-9');
  if v_row ->> 'documentId' <> 'o-2' or (v_row ->> 'quantity')::numeric <> 1 or (v_row ->> 'fulfilled')::numeric <> 0 then
    raise exception 'transfer %', v_row;
  end if;
  if (select status || ':' || quantity::text from better_supabase.stock_allocations where id = v_id) <> 'fulfilled:2.000000' then
    raise exception 'source %', (select to_jsonb(x) from better_supabase.stock_allocations x where id = v_id);
  end if;
  -- An allocation that delivered nothing stays as released.
  v_other := (better_supabase.allocate_stock('${TENANT}', v_variant, v_here, 2, 'order', 'o-3', 'l-1') ->> 'id')::uuid;
  if better_supabase.release_allocations('${TENANT}', 'order', 'o-3') <> 1 then
    raise exception 'released count';
  end if;
  if (select status from better_supabase.stock_allocations where id = v_other) <> 'released' then
    raise exception 'released row';
  end if;
end $$;`,
    );
  });

  it("follows the options", async () => {
    await runs(
      ALL_OPTIONS,
      `do $$
${SETUP}
  v_id := (better_supabase.allocate_stock('${TENANT}', v_variant, v_here, 10, 'quote', 'q-1', 'l-1') ->> 'id')::uuid;
  -- An app's own security definer function runs as the owner with the caller's
  -- claims: the checked function refuses, the unchecked one doesn't. The caller
  -- can't read the organization, so the allocation answers as a missing one.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000aa"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  v_failed := false;
  begin
    perform better_supabase.transfer_allocation(v_id, 'order', 'o-1', 'l-1');
  exception when others then
    v_failed := sqlerrm = 'allocation not found';
  end;
  if not v_failed then
    raise exception 'the checked transfer ran without the permission';
  end if;
  -- transferBackorders false moves the 6 held only; the backorder stays.
  v_row := better_supabase.transfer_allocation_unchecked(v_id, 'order', 'o-1', 'l-1');
  if (v_row ->> 'quantity')::numeric <> 6 or (v_row ->> 'allocated')::numeric <> 6 then
    raise exception 'held-only transfer %', v_row;
  end if;
  if (select quantity::text || ':' || allocated::text from better_supabase.stock_allocations where id = v_id) <> '4.000000:0.000000' then
    raise exception 'backorder left %', (select to_jsonb(x) from better_supabase.stock_allocations x where id = v_id);
  end if;
  v_other := (v_row ->> 'id')::uuid;
  -- Nothing held is nothing to transfer.
  v_failed := false;
  begin
    perform better_supabase.transfer_allocation_unchecked(v_id, 'order', 'o-1', 'l-1');
  exception when others then
    v_failed := sqlerrm like '%holds no stock%';
  end;
  if not v_failed then
    raise exception 'transferred an allocation that holds nothing';
  end if;
  -- Stock arrives for the backorder, and the transfer merges into the open
  -- allocation of the target line; the source row goes.
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform better_supabase.adjust_stock(v_variant, v_here, 4, 'receipt', null);
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000aa"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  v_row := better_supabase.transfer_allocation_unchecked(v_id, 'order', 'o-1', 'l-1');
  if (v_row ->> 'id')::uuid <> v_other or (v_row ->> 'quantity')::numeric <> 10 or (v_row ->> 'allocated')::numeric <> 10 then
    raise exception 'merge %', v_row;
  end if;
  if exists (select 1 from better_supabase.stock_allocations where id = v_id) then
    raise exception 'the merged source row stayed';
  end if;
  -- releasedAllocations delete: a release that delivered nothing deletes the row.
  v_row := better_supabase.release_allocation_unchecked(v_other);
  if v_row ->> 'status' <> 'released' or exists (select 1 from better_supabase.stock_allocations where id = v_other) then
    raise exception 'deleted release %', v_row;
  end if;
  if (select reserved from better_supabase.stock_levels where variant_id = v_variant and location_id = v_here) <> 0 then
    raise exception 'reserved stock left';
  end if;
end $$;`,
    );
  });

  it("rejects unknown partialRelease values and emits held-only partial release SQL", () => {
    expect(() =>
      sqlOf({
        modules: { inventory: { options: { partialRelease: "invalid" } } },
      }),
    ).toThrow(/partialRelease/u);

    const sql = sqlOf({
      modules: { inventory: { options: { partialRelease: "held-only" } } },
    });

    expect(bodyOf(sql, "release_allocation")).toContain(
      "cannot release more held stock than the allocation holds",
    );
    expect(bodyOf(sql, "release_line_allocations")).toContain(
      "least(v_row.allocated, v_left)",
    );
  });
});
