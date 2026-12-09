import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

// defaultCountLocation's onUnknown and onAmbiguous on one database: a count
// whose location is unknown, or that names none among several, goes to the
// default location with a warning when the flag says "default", and is
// refused when it says "error". Each test is rolled back.
const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create schema if not exists realtime;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true)
returns void language sql as $$ select $$;
`;

const BLOCKS = ["catalog", "inventory"];

const options = (flags: Readonly<Record<string, string>>) => ({
  modules: {
    queue: { options: { backend: "table" } },
    inventory: {
      options: {
        defaultCountLocation: {
          code: "MAIN",
          name: "Main warehouse",
          ...flags,
        },
      },
    },
  },
});

/** Import_stock_count rendered with `flags`, on its own. */
const targetOf = (flags: Readonly<Record<string, string>>): string => {
  const sql = renderBlocks(BLOCKS, options(flags))
    .filter((file) => file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

  const start = sql.indexOf("-- The import target of the stock_count entity");
  const end = sql.indexOf("$$;", sql.indexOf("as $$", start)) + 3;

  return sql.slice(start, end);
};

const SETUP = `
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);
insert into better_supabase.inventory_locations (tenant_id, code, name)
values ('${TENANT}', 'A', 'A'), ('${TENANT}', 'B', 'B');`;

const count = (data: string): string =>
  `better_supabase.import_stock_count(gen_random_uuid(), '{"tenant": "${TENANT}", "data": ${data}}'::jsonb, null)`;

describe("default count location flags", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  const check = async (block: string): Promise<void> => {
    const driver = connection?.driver;

    if (!driver) {
      throw new Error("the database did not boot");
    }

    await driver.exec("begin");

    try {
      await driver.exec(`${SETUP}\n${block}`);
    } finally {
      await driver.exec("rollback");
    }
  };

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

    const files = renderBlocks(BLOCKS, options({}));

    await migrateLite(connection, [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("refuses an unknown or ambiguous location by default", async () => {
    for (const data of ['{"location": "NOPE", "lines": []}', '{"lines": []}']) {
      await expect(check(`select ${count(data)};`)).rejects.toThrow(
        /location/u,
      );
    }
  });

  it("sends a count with an unknown location to the default one, with a warning", async () => {
    await expect(
      check(`${targetOf({ onUnknown: "default" })}
do $$
declare
  v_out jsonb;
begin
  v_out := ${count('{"location": "NOPE", "lines": []}')};
  if (select l.code from better_supabase.stock_counts c join better_supabase.inventory_locations l on l.id = c.location_id
      where c.id = (v_out ->> 'subjectId')::uuid) <> 'MAIN' then
    raise exception 'the count did not go to MAIN';
  end if;
  if v_out -> 'warnings' -> 0 ->> 'code' <> 'IMPORT_COUNT_LOCATION_DEFAULTED' or v_out -> 'warnings' -> 0 ->> 'location' <> 'NOPE' then
    raise exception 'expected the warning with the unresolved name: %', v_out;
  end if;
  v_out := ${count(`{"locationId": "${"0".repeat(8)}-0000-4000-8000-000000000000", "lines": []}`)};
  if v_out -> 'warnings' -> 0 ->> 'location' <> '00000000-0000-4000-8000-000000000000' then
    raise exception 'an unknown locationId is not defaulted: %', v_out;
  end if;
  v_out := ${count('{"location": "A", "lines": []}')};
  if jsonb_array_length(v_out -> 'warnings') <> 0 then
    raise exception 'a known location got a warning: %', v_out;
  end if;
  begin
    perform ${count('{"lines": []}')};
    raise exception 'an ambiguous count was accepted';
  exception when sqlstate '22023' then
    null;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("sends a count without a location among several to the default one, with a warning", async () => {
    await expect(
      check(`${targetOf({ onAmbiguous: "default" })}
do $$
declare
  v_out jsonb;
begin
  v_out := ${count('{"lines": []}')};
  if (select l.code from better_supabase.stock_counts c join better_supabase.inventory_locations l on l.id = c.location_id
      where c.id = (v_out ->> 'subjectId')::uuid) <> 'MAIN' then
    raise exception 'the count did not go to MAIN';
  end if;
  if v_out -> 'warnings' -> 0 ->> 'code' <> 'IMPORT_COUNT_LOCATION_DEFAULTED' or v_out -> 'warnings' -> 0 -> 'location' <> 'null'::jsonb then
    raise exception 'expected the warning without a name: %', v_out;
  end if;
  begin
    perform ${count('{"location": "NOPE", "lines": []}')};
    raise exception 'an unknown location was accepted';
  exception when sqlstate '22023' then
    null;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a flag it does not know", () => {
    expect(() => targetOf({ onUnknown: "skip" })).toThrow(/onUnknown/u);
  });
});
