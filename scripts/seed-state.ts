// Whether the local database holds the example app's seed rows. The pgTAP
// files create their own fixtures next to the library seed (`seed.sql`), and
// the example's rows reuse their ids and names, so pgTAP runs on a library
// reset only (`pnpm supabase:reset:library`), as CI's database job does.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Client } from "pg";
import * as v from "valibot";

const EXAMPLE_SEED = join(import.meta.dirname, "../supabase/seeds/example.sql");

export const LIBRARY_RESET =
  "pgTAP needs the library seed only, and this database holds the example app's rows (supabase/seeds/example.sql), which reuse the ids its files create; run `pnpm supabase:reset:library` first.";

interface SeedMarker {
  readonly table: string;
  readonly id: string;
}

/** The first row the example seed inserts with a literal id. */
export function exampleMarker(sql: string): SeedMarker | undefined {
  const match =
    /insert into ([a-z_]+\.[a-z_]+) \(id,[^)]*\) values\s*\(\s*'([0-9a-f-]{36})'/.exec(
      sql,
    );

  return match?.[1] === undefined || match[2] === undefined
    ? undefined
    : { table: match[1], id: match[2] };
}

/** Whether the database at `url` holds the example seed's marker row. */
export async function hasExampleRows(url: string): Promise<boolean> {
  const marker = exampleMarker(readFileSync(EXAMPLE_SEED, "utf-8"));

  if (marker === undefined) {
    throw new Error(
      "seed-state: supabase/seeds/example.sql has no insert with a literal id to recognize it by.",
    );
  }

  const client = new Client({ connectionString: url });

  try {
    await client.connect();

    const result = await client.query(
      `select exists (select 1 from ${marker.table} where id = $1::uuid) as seeded`,
      [marker.id],
    );

    return (
      v.parse(v.array(v.object({ seeded: v.boolean() })), result.rows)[0]
        ?.seeded === true
    );
  } catch {
    return false;
  } finally {
    await client.end();
  }
}
