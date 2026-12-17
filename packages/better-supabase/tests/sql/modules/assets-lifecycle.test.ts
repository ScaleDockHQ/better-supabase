import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const STATUSES = [
  "purchased",
  "preparing",
  "for_sale",
  "reserved",
  "sold",
  "delivered",
];

// A dealer's trading lifecycle, as the vehicle-dealer preset sets it.
const TRADING: AnyBlocksConfig = {
  assets: {
    options: {
      statuses: STATUSES,
      lifecycle: {
        initial: "purchased",
        transitions: {
          purchased: ["preparing", "for_sale", "active"],
          preparing: ["for_sale"],
          for_sale: ["preparing", "reserved", "sold"],
          reserved: ["for_sale", "sold"],
          sold: ["for_sale", "delivered"],
        },
      },
    },
  },
};

const files = (modules: AnyBlocksConfig) =>
  renderBlocks(["assets"], { modules });

const modulesOf = (rendered: ReturnType<typeof files>): readonly string[] => [
  ...new Set(rendered.map((file) => file.module)),
];

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const LAYOUT: LiteLayout = {
  migrations: [
    ROLES,
    ...files(TRADING)
      .filter((file) => file.kind === "schema")
      .map((file) =>
        file.contents
          .replaceAll(
            /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
            "",
          )
          .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
      ),
  ],
};

const db = liteLayouts([LAYOUT]);

// Runs body as the service role with a car the dealer just bought.
const check = (body: string): string => `do $$
declare
  v_car uuid;
  v_row jsonb;
  v_state text;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_car := (better_supabase.create_asset('${TENANT}', 'vehicle', 'Coupe 12-AB-34') ->> 'id')::uuid;
${body}
end $$;`;

// Raises unless statement fails with hint.
const fails = (statement: string, hint: string): string => `
  begin
    ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`;

const move = (status: string): string =>
  `v_row := better_supabase.update_asset(v_car, '{"status": "${status}"}')`;

describe("assets with a lifecycle", () => {
  it("installs the state-machine block first and attaches the trigger to the assets table", () => {
    const rendered = files(TRADING);
    const modules = modulesOf(rendered);

    expect(modules.indexOf("state-machine")).toBeGreaterThanOrEqual(0);
    expect(modules.indexOf("state-machine")).toBeLessThan(
      modules.indexOf("assets"),
    );

    const assets = rendered
      .filter((file) => file.module === "assets" && file.kind === "schema")
      .map((file) => file.contents)
      .join("\n");

    expect(assets).toContain("create trigger bsb_transition_asset");
    expect(assets).toContain(`"status" text not null default 'purchased'`);
  });

  it("leaves the state-machine block out without a lifecycle", () => {
    const rendered = files({});

    expect(modulesOf(rendered)).not.toContain("state-machine");
    expect(
      rendered.some((file) => file.contents.includes("bsb_transition_asset")),
    ).toBe(false);
  });

  it("refuses a status the assets table doesn't accept", () => {
    expect(() =>
      files({
        assets: {
          options: { lifecycle: { transitions: { active: ["sold"] } } },
        },
      }),
    ).toThrow(/lifecycle\.transitions\.active lists statuses/u);

    expect(() =>
      files({
        assets: {
          options: { lifecycle: { transitions: { sold: ["active"] } } },
        },
      }),
    ).toThrow(/lifecycle\.transitions\.sold is not an asset status/u);

    expect(() =>
      files({
        assets: { options: { lifecycle: { initial: "new", transitions: {} } } },
      }),
    ).toThrow(/lifecycle\.initial must be one of the asset statuses/u);
  });

  it("starts a car purchased and moves it through the sale to delivery", async () => {
    await db.run(
      LAYOUT,
      check(`
  if (select status from better_supabase.assets where id = v_car) <> 'purchased' then
    raise exception 'a new car starts purchased';
  end if;
  ${move("preparing")};
  ${move("for_sale")};
  ${move("reserved")};
  -- The buyer cancels the reservation: the car is for sale again.
  ${move("for_sale")};
  ${move("sold")};
  ${move("delivered")};
  if v_row ->> 'status' <> 'delivered' then
    raise exception 'status: %', v_row;
  end if;
  if (select count(*) from better_supabase.status_history h where h.subject_type = 'asset' and h.subject_id = v_car::text) <> 6 then
    raise exception 'history: %', (select jsonb_agg(to_jsonb(h)) from better_supabase.status_history h where h.subject_id = v_car::text);
  end if;
  -- A delivered car leaves the registry.
  ${move("retired")};`),
    );
  });

  it("refuses a move the lifecycle doesn't allow", async () => {
    await db.run(
      LAYOUT,
      check(`
${fails(move("sold"), "STATE_TRANSITION_INVALID")}
  ${move("for_sale")};
${fails(move("delivered"), "STATE_TRANSITION_INVALID")}
${fails(move("purchased"), "STATE_TRANSITION_INVALID")}`),
    );
  });

  it("keeps the block's own moves: maintenance and back, and retiring", async () => {
    await db.run(
      LAYOUT,
      check(`
  ${move("active")};
  ${move("maintenance")};
  ${move("active")};
  ${move("retired")};
${fails(move("active"), "STATE_TRANSITION_INVALID")}`),
    );
  });
});
