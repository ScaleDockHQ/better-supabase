import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import {
  servicesOf,
  superuserUrl,
  templateKey,
} from "../../src/cli/db-reset.ts";

let root: string | undefined;

afterEach(async () => {
  if (root !== undefined) {
    await rm(root, { recursive: true, force: true });
    root = undefined;
  }
});

async function project(): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "bsb-reset-"));
  await mkdir(join(dir, "supabase", "migrations"), { recursive: true });
  await writeFile(
    join(dir, "supabase", "config.toml"),
    'project_id = "x"\n[db.seed]\nenabled = true\nsql_paths = ["./seed.sql"]\n',
  );
  await writeFile(
    join(dir, "supabase", "migrations", "20260101000000_init.sql"),
    "create table t (id int);\n",
  );
  await writeFile(
    join(dir, "supabase", "seed.sql"),
    "insert into t values (1);\n",
  );

  return dir;
}

describe("superuserUrl", () => {
  it("swaps the user and the database", () => {
    expect(
      superuserUrl(
        "postgresql://postgres:postgres@127.0.0.1:5432/postgres",
        "template1",
      ),
    ).toBe("postgresql://supabase_admin:postgres@127.0.0.1:5432/template1");
  });
});

describe("servicesOf", () => {
  it("maps application names to services", () => {
    expect(
      servicesOf([
        "postgrest",
        "supabase_auth_admin",
        "storage-api",
        "realtime_rls",
        "pg_cron scheduler",
      ]),
    ).toEqual(["auth", "realtime", "rest", "storage"]);
  });
});

describe("templateKey", () => {
  it("changes with a migration, a seed file and --no-seed", async () => {
    root = await project();
    const seeded = await templateKey(root, { seed: true });
    const again = await templateKey(root, { seed: true });
    const unseeded = await templateKey(root, { seed: false });

    expect(again.key).toBe(seeded.key);
    expect(seeded.migrations).toBe(1);
    expect(seeded.seedFiles).toBe(1);
    expect(unseeded.key).not.toBe(seeded.key);

    await writeFile(
      join(root, "supabase", "seed.sql"),
      "insert into t values (2);\n",
    );
    const reseeded = await templateKey(root, { seed: true });
    expect(reseeded.key).not.toBe(seeded.key);
    expect((await templateKey(root, { seed: false })).key).toBe(unseeded.key);

    await writeFile(
      join(root, "supabase", "migrations", "20260102000000_more.sql"),
      "alter table t add column v int;\n",
    );
    expect((await templateKey(root, { seed: false })).key).not.toBe(
      unseeded.key,
    );
  });
});
