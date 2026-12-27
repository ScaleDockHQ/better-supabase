import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { createDatabase } from "../../src/database/index.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import { fakePgPool } from "../fixtures/fake-pg-pool.ts";
import { schema } from "../fixtures/generated-camel.ts";

export const TENANT = "00000000-0000-4000-8000-000000000001";
export const USER = "00000000-0000-4000-8000-0000000000ff";

export const claims = {
  sub: USER,
  role: "authenticated",
  tenant_id: TENANT,
} as const;

type Answer = (text: string, values: readonly unknown[]) => unknown[];

/** A database on a fake pool, without plugins. */
function plain(answer?: Answer) {
  const fake = fakePgPool(answer);
  const definition = createSupabase(schema);
  const postgres = createPostgres({ pool: fake.pool });

  return {
    fake,
    definition,
    database: createDatabase(definition, { postgres }),
  };
}

/** A database on a fake pool with the tenant and trash extensions. */
function scoped(answer?: Answer) {
  const fake = fakePgPool(answer);

  const definition = createSupabase(schema)
    .use(trashExtension())
    .use(membershipsExtension());

  const postgres = createPostgres({ pool: fake.pool });

  return {
    fake,
    definition,
    database: createDatabase(definition, { postgres }),
  };
}

export const plainDatabase: typeof plain = plain;
export const scopedDatabase: typeof scoped = scoped;

/** The statements a db sent, without the transaction around them. */
export function statements(log: readonly string[]): string[] {
  return log.filter(
    (text) => !/^(begin|commit|rollback|select set_config)/.test(text),
  );
}
