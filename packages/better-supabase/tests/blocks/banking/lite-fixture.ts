import { afterAll, beforeAll } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { SqlClient } from "../../../src/postgres/executor.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const SERVICE = `
select set_config('request.jwt.claims', '{"role":"service_role"}', false);
select set_config('request.jwt.claim.role', 'service_role', false);
`;

/** An in-memory database with the blocks, set up once for a `describe`. */
export function useLiteBlocks(blocks: Parameters<typeof renderBlocks>[0]): {
  readonly query: <R>(text: string, params?: unknown[]) => Promise<R[]>;
  readonly sql: SqlClient;
} {
  let connection: PgliteConnection | undefined;

  const query = async <R>(text: string, params?: unknown[]): Promise<R[]> => {
    // SAFETY: PGlite's query takes parameters; the runtime type leaves them out.
    const driver = connection?.driver as unknown as {
      query(text: string, params?: unknown[]): Promise<{ rows: unknown[] }>;
    };

    // SAFETY: each caller names the row type its statement selects.
    return (await driver.query(text, params)).rows as R[];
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

    const files = renderBlocks(blocks);

    await migrateLite(connection, [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) =>
          file.contents.replaceAll(
            /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
            "",
          ),
        ),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(SERVICE);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  const sql: SqlClient = {
    queryRaw: query,
    transaction: <T>(fn: (client: SqlClient) => Promise<T>) => fn(sql),
  };

  return { query, sql };
}
