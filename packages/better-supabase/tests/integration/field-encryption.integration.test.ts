import { Pool } from "pg";
import { afterAll, afterEach, beforeEach, describe, expect, it } from "vitest";

import type { AppTablesConfig } from "../../src/config/types/app-tables.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";
import type { TestUser } from "./block-session.ts";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

// Encrypted columns are ciphertext at rest and decrypt through
// `<table>_reveal`, which audits each call per tenant (ADR 0087). A lookup
// column keeps an HMAC of the value that `<table>_find` matches.
const TABLES: AppTablesConfig = {
  it_charts: {
    columns: {
      title: { type: "text", nullable: false },
      diagnosis: { type: "text", encrypted: true },
      dose: { type: "numeric", encrypted: true, min: 0 },
      bsn: { type: "text", format: "bsn", encrypted: true, lookup: true },
    },
    auditReads: true,
  },
};

const BLOCKS = [
  "memberships",
  "permissions",
  "organizations",
  "updated-at",
  "audit",
  "field-encryption",
  "custom-fields",
];

const LAYOUT: BlockSqlLayout = {
  appTables: TABLES,
  modules: {
    "custom-fields": {
      options: {
        auditReads: true,
        valueWrite: { contact: "custom_fields.manage" },
      },
    },
  },
};

describe.skipIf(!live)("field encryption", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });
  let s: BlockSession;
  let ann: TestUser;
  let annOrg: string;

  beforeEach(async () => {
    s = await BlockSession.open(pool);
    await s.install(BLOCKS, LAYOUT);
    ann = await s.user("ann");
    annOrg = await s.organization(ann);
  });

  afterEach(async () => {
    await s.close();
  });

  afterAll(async () => {
    await pool.end();
  });

  const charts = async (): Promise<string[]> => {
    await s.asRole(ann);

    for (const [title, diagnosis, dose] of [
      ["A", "asthma", "2.5"],
      ["B", "flu", "1"],
    ]) {
      await s.client.query(
        "insert into public.it_charts (organization_id, title, diagnosis, dose) values ($1, $2, $3, $4)",
        [annOrg, title, diagnosis, dose],
      );
    }

    await s.service();

    return (
      await s.rows<{ id: string }>(
        "select id::text from public.it_charts order by title",
      )
    ).map((row) => row.id);
  };

  it("stores ciphertext and reveals the configured type to a member", async () => {
    const ids = await charts();

    const stored = await s.rows<{ diagnosis: string; dose: string }>(
      "select diagnosis, dose from public.it_charts order by title",
    );

    expect(stored.every((row) => row.diagnosis.startsWith("bsf1:"))).toBe(true);
    expect(stored.every((row) => row.dose.startsWith("bsf1:"))).toBe(true);

    await s.asRole(ann);

    expect(await s.hint("select diagnosis from public.it_charts")).toMatch(
      /privileges/u,
    );

    const revealed = await s.rows<{ diagnosis: string; dose: string }>(
      "select diagnosis, dose::text from public.it_charts_reveal($1::uuid[]) order by diagnosis",
      [ids],
    );

    expect(revealed).toEqual([
      { diagnosis: "asthma", dose: "2.5" },
      { diagnosis: "flu", dose: "1" },
    ]);
  });

  it("writes one read entry per tenant and call, naming the rows", async () => {
    const ids = await charts();

    await s.asRole(ann);
    await s.client.query("select * from public.it_charts_reveal($1::uuid[])", [
      ids,
    ]);
    await s.client.query("select * from public.it_charts_reveal($1::uuid[])", [
      ids.slice(0, 1),
    ]);
    await s.service();

    const entries = await s.rows<{
      category: string;
      record_id: string | null;
      count: number;
    }>(
      `select category, record_id, jsonb_array_length(metadata -> 'ids') as count
       from better_supabase.audit_events
       where event_type = 'it_charts.viewed' and tenant_id = $1 and actor_id = $2
       order by occurred_at, id`,
      [annOrg, ann.id],
    );

    expect(entries).toEqual([
      { category: "read", record_id: null, count: 2 },
      { category: "read", record_id: ids[0], count: 1 },
    ]);
  });

  it("reveals nothing outside the caller's scope and refuses anon and big batches", async () => {
    const ids = await charts();
    const bob = await s.user("bob");
    await s.organization(bob);

    await s.asRole(bob);

    expect(
      await s.value<number>(
        "(select count(*)::int from public.it_charts_reveal($1::uuid[]))",
        [ids],
      ),
    ).toBe(0);

    expect(
      await s.hint(
        "select * from public.it_charts_reveal(array(select gen_random_uuid() from generate_series(1, 501)))",
      ),
    ).toBe("APP_REVEAL_TOO_MANY");

    await s.asRole("anon");

    expect(
      await s.hint("select * from public.it_charts_reveal(array[]::uuid[])"),
    ).toMatch(/permission denied/u);
  });

  it("checks bounds before it seals and keeps ciphertext an update leaves alone", async () => {
    await charts();
    await s.asRole(ann);

    expect(
      await s.hint(
        "insert into public.it_charts (organization_id, title, dose) values ($1, 'C', '-1')",
        [annOrg],
      ),
    ).toMatch(/it_charts_dose_check/u);

    await s.service();

    const before = await s.value<string>(
      "(select diagnosis from public.it_charts where title = 'A')",
    );

    await s.client.query(
      "update public.it_charts set title = 'A2' where title = 'A'",
    );

    expect(
      await s.value<string>(
        "(select diagnosis from public.it_charts where title = 'A2')",
      ),
    ).toBe(before);
  });

  it("seals an upsert's values once and hashes its lookup again", async () => {
    const [id] = await charts();

    const upsert = `insert into public.it_charts (id, organization_id, title, diagnosis, bsn)
      values ($1, $2, 'A', $3, $4)
      on conflict (id) do update set diagnosis = excluded.diagnosis, bsn = excluded.bsn`;

    await s.client.query(upsert, [id, annOrg, "migraine", "111222333"]);
    await s.client.query(upsert, [id, annOrg, "sinusitis", "123456782"]);
    await s.asRole(ann);

    expect(
      await s.rows<{ diagnosis: string; bsn: string }>(
        "select diagnosis, bsn from public.it_charts_reveal(array[$1]::uuid[])",
        [id],
      ),
    ).toEqual([{ diagnosis: "sinusitis", bsn: "123456782" }]);
    expect(
      await s.rows<{ id: string }>(
        "select id::text from public.it_charts_find('bsn', '123456782')",
      ),
    ).toEqual([{ id }]);
    expect(
      await s.value<number>(
        "(select count(*)::int from public.it_charts_find('bsn', '111222333'))",
      ),
    ).toBe(0);
  });

  it("finds rows by an encrypted value's lookup, only in the caller's tenants", async () => {
    await s.asRole(ann);
    await s.client.query(
      "insert into public.it_charts (organization_id, title, bsn) values ($1, 'P', '111222333'), ($1, 'Q', '123456782')",
      [annOrg],
    );

    const found = await s.rows<{ title: string }>(
      "select c.title from public.it_charts_find('bsn', ' 111222333 ') f join public.it_charts c on c.id = f.id",
    );

    expect(found).toEqual([{ title: "P" }]);
    expect(
      await s.hint("select * from public.it_charts_find('dose', '1')"),
    ).toBe("APP_FIND_COLUMN");
    expect(
      await s.hint(
        "insert into public.it_charts (organization_id, title, bsn) values ($1, 'R', '123456789')",
        [annOrg],
      ),
    ).toMatch(/it_charts_bsn_check/u);

    await s.service();
    const bob = await s.user("bob");
    await s.organization(bob);
    await s.asRole(bob);

    expect(
      await s.value<number>(
        "(select count(*)::int from public.it_charts_find('bsn', '111222333'))",
      ),
    ).toBe(0);

    await s.service();

    const stored = await s.value<string>(
      "(select encode(bsn_lookup, 'hex') from public.it_charts where title = 'P')",
    );

    expect(
      await s.value<string>(
        "(select encode(better_supabase.field_lookup($1, '111222333'), 'hex'))",
        [`tenant:${annOrg}`],
      ),
    ).toBe(stored);

    await s.client.query(
      "update public.it_charts set bsn_lookup = '\\x00' where title = 'P'",
    );

    expect(
      await s.value<string>(
        "(select encode(bsn_lookup, 'hex') from public.it_charts where title = 'P')",
      ),
    ).toBe(stored);

    await s.client.query("select better_supabase.drop_field_key($1)", [
      `tenant:${annOrg}`,
    ]);

    expect(
      await s.value<number>(
        "(select count(*)::int from public.it_charts_find('bsn', '111222333'))",
      ),
    ).toBe(0);
  });

  // EX-1605: the key dates, the encrypted columns and a rotation members can run.
  it("rotates a tenant key and every value reads and finds the same after", async () => {
    const ids = await charts();
    const owner = `tenant:${annOrg}`;

    await s.asRole(ann);
    await s.client.query(
      "insert into public.it_charts (organization_id, title, bsn) values ($1, 'P', '111222333')",
      [annOrg],
    );

    const statusOf = async () =>
      (
        await s.value<
          readonly {
            readonly owner: string;
            readonly key_created_at: string | null;
            readonly key_rotated_at: string | null;
            readonly columns: readonly { readonly column: string }[];
          }[]
        >("better_supabase.field_key_status()")
      ).find((entry) => entry.owner === owner);

    const status = await statusOf();

    expect(status?.key_created_at).not.toBeNull();
    expect(status?.key_rotated_at).toBeNull();
    expect(status?.columns.map((column) => column.column).toSorted()).toEqual([
      "bsn",
      "diagnosis",
      "dose",
    ]);
    expect(JSON.stringify(status)).not.toMatch(/bsf1:/u);

    await s.service();

    const before = await s.rows<{ diagnosis: string | null }>(
      "select diagnosis from public.it_charts order by title",
    );

    await s.asRole(ann);

    // The session is one transaction, so the key's Vault row keeps one
    // timestamp; the rotation reports its own time instead.
    const rotated = await s.value<{
      readonly values: number;
      readonly rotated_at: string | null;
    }>("better_supabase.rotate_field_key($1)", [owner]);

    expect(rotated.values).toBe(3);
    expect(rotated.rotated_at).not.toBeNull();
    expect(
      await s.rows<{ diagnosis: string; dose: string }>(
        "select diagnosis, dose::text from public.it_charts_reveal($1::uuid[]) order by diagnosis",
        [ids],
      ),
    ).toEqual([
      { diagnosis: "asthma", dose: "2.5" },
      { diagnosis: "flu", dose: "1" },
    ]);
    expect(
      await s.rows<{ title: string }>(
        "select c.title from public.it_charts_find('bsn', '111222333') f join public.it_charts c on c.id = f.id",
      ),
    ).toEqual([{ title: "P" }]);

    await s.service();

    const after = await s.rows<{ diagnosis: string | null }>(
      "select diagnosis from public.it_charts order by title",
    );

    expect(after[0]?.diagnosis).not.toBe(before[0]?.diagnosis);

    const bob = await s.user("bob");
    await s.organization(bob);
    await s.asRole(bob);

    expect(
      await s.hint("select better_supabase.rotate_field_key($1)", [owner]),
    ).toBe("FIELD_KEY_FORBIDDEN");
  });

  it("checks identifier formats of custom field values", async () => {
    await s.asRole(ann);

    const definition = await s.value<string>(
      "(better_supabase.upsert_field_definition($1, 'contact', 'iban', 'IBAN', 'iban', false) ->> 'id')",
      [annOrg],
    );

    await s.client.query(
      "select better_supabase.set_field_value($1, 'contact', 'c-1', $2, 'NL91ABNA0417164300')",
      [annOrg, definition],
    );

    expect(
      await s.hint(
        "select better_supabase.set_field_value($1, 'contact', 'c-2', $2, 'NL91ABNA0417164301')",
        [annOrg, definition],
      ),
    ).toBe("CUSTOM_FIELD_VALUE_INVALID");
  });

  it("encrypts a custom field's values, audits the read and shreds them with the key", async () => {
    await s.asRole(ann);

    const definition = await s.value<string>(
      "(better_supabase.upsert_field_definition($1, 'contact', 'notes', 'Notes', 'text', false) ->> 'id')",
      [annOrg],
    );

    await s.client.query(
      "select better_supabase.set_field_value($1, 'contact', 'c-1', $2, 'before')",
      [annOrg, definition],
    );
    await s.client.query(
      "select better_supabase.encrypt_field_definition($1)",
      [definition],
    );
    await s.client.query(
      "select better_supabase.set_field_value($1, 'contact', 'c-2', $2, 'after')",
      [annOrg, definition],
    );

    await s.service();

    expect(
      await s.value<boolean>(
        "(select bool_and(left(value_text, 5) = 'bsf1:') from better_supabase.field_values where definition_id = $1)",
        [definition],
      ),
    ).toBe(true);

    await s.asRole(ann);

    expect(
      await s.value<string>(
        "(better_supabase.get_field_values($1, 'contact', 'c-1') -> 0 ->> 'text')",
        [annOrg],
      ),
    ).toBe("before");

    await s.service();

    expect(
      await s.value<number>(
        "(select count(*)::int from better_supabase.audit_events where event_type = 'field_value.viewed' and category = 'read' and tenant_id = $1)",
        [annOrg],
      ),
    ).toBe(1);

    await s.client.query("select better_supabase.drop_field_key($1)", [
      `tenant:${annOrg}`,
    ]);

    expect(
      await s.value<string | null>(
        "(better_supabase.get_field_values($1, 'contact', 'c-2') -> 0 ->> 'text')",
        [annOrg],
      ),
    ).toBeNull();
  });
});

describe.skipIf(!live)(
  "field encryption: sealed columns with a seal trigger",
  () => {
    const pool = new Pool({ connectionString: dbUrl, max: 2 });

    afterAll(async () => {
      await pool.end();
    });

    it("seals plain values on write, keeps ciphertext, and reseals on a move", async () => {
      const s = await BlockSession.open(pool);

      try {
        await s.client.query(`create schema sealed_it;
create table sealed_it.secrets (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  token text,
  note text
);`);
        await s.install(BLOCKS, {
          modules: {
            "field-encryption": {
              options: {
                sealed: [
                  {
                    table: "sealed_it.secrets",
                    columns: ["token"],
                    owner: "tenant",
                    column: "org_id",
                    trigger: true,
                  },
                ],
              },
            },
          },
        });

        const ann = await s.user("ann");
        const bea = await s.user("bea");
        const annOrg = await s.organization(ann);
        const beaOrg = await s.organization(bea);

        await s.service();

        const [inserted] = await s.rows<{ id: string }>(
          "insert into sealed_it.secrets (org_id, token, note) values ($1, 'hunter2', 'plain') returning id::text as id",
          [annOrg],
        );

        const id = inserted?.id;

        const read = async () =>
          s.rows<{ stored: string; plain: string; note: string }>(
            `select x.token as stored, x.note,
             better_supabase.field_decrypt('tenant:' || x.org_id::text, x.token) as plain
           from sealed_it.secrets x where x.id = $1`,
            [id],
          );

        const [first] = await read();

        expect(first?.stored.startsWith("bsf1:")).toBe(true);
        expect(first).toMatchObject({ plain: "hunter2", note: "plain" });

        await s.client.query(
          "update sealed_it.secrets set note = 'other' where id = $1",
          [id],
        );

        expect((await read())[0]?.stored).toBe(first?.stored);

        await s.client.query(
          "update sealed_it.secrets set org_id = $2 where id = $1",
          [id, beaOrg],
        );

        const [moved] = await read();

        expect(moved?.stored).not.toBe(first?.stored);
        expect(moved?.plain).toBe("hunter2");

        await s.client.query(
          "update sealed_it.secrets set token = null where id = $1",
          [id],
        );

        expect((await read())[0]?.stored).toBeNull();
      } finally {
        await s.close();
      }
    });
  },
);

describe.skipIf(!live)("field encryption: a reveal for sealed columns", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(async () => {
    await pool.end();
  });

  it("reveals to the service role, to callers the guard allows, and to no one else", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.client.query(`create schema reveal_it;
create table reveal_it.secrets (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  connection_id uuid not null,
  owner_user uuid not null,
  token text
);
create table reveal_it.keys (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  token text
);
grant select on reveal_it.secrets to authenticated;
create function reveal_it.reveal_allowed(owner uuid, key uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from reveal_it.secrets s
    where s.org_id = owner and s.connection_id = key and s.owner_user = (select auth.uid())
  );
$$;
grant usage on schema reveal_it to authenticated;
grant execute on function reveal_it.reveal_allowed(uuid, uuid) to authenticated;`);
      await s.install(BLOCKS, {
        modules: {
          "field-encryption": {
            options: {
              sealed: [
                {
                  table: "reveal_it.secrets",
                  columns: ["token"],
                  owner: "tenant",
                  column: "org_id",
                  trigger: true,
                  reveal: {
                    by: "connection_id",
                    guard: "reveal_it.reveal_allowed",
                  },
                },
                {
                  table: "reveal_it.keys",
                  columns: ["token"],
                  owner: "tenant",
                  column: "org_id",
                  trigger: true,
                  reveal: true,
                },
              ],
            },
          },
        },
      });

      const ann = await s.user("ann");
      const bea = await s.user("bea");
      const org = await s.organization(ann, { member: bea });
      const connection = crypto.randomUUID();

      await s.service();
      await s.client.query(
        "insert into reveal_it.secrets (org_id, connection_id, owner_user, token) values ($1, $2, $3, 'hunter2')",
        [org, connection, ann.id],
      );

      const [inserted] = await s.rows<{ id: string }>(
        "insert into reveal_it.keys (org_id, token) values ($1, 's3cret') returning id::text",
        [org],
      );

      const key = inserted?.id;

      const reveal = `select connection_id::text, token from public.reveal_it__secrets_reveal($1::uuid, array[$2::uuid])`;

      expect(await s.rows(reveal, [org, connection])).toEqual([
        { connection_id: connection, token: "hunter2" },
      ]);
      expect(
        await s.rows(
          "select id::text, token from public.reveal_it__keys_reveal($1::uuid, array[$2::uuid])",
          [org, key],
        ),
      ).toEqual([{ id: key, token: "s3cret" }]);

      await s.asRole(ann);

      expect(await s.rows(reveal, [org, connection])).toEqual([
        { connection_id: connection, token: "hunter2" },
      ]);
      expect(
        await s.hint(
          "select * from public.reveal_it__keys_reveal($1::uuid, array[$2::uuid])",
          [org, key],
        ),
      ).toMatch(/permission denied|FIELD_REVEAL_FORBIDDEN/u);

      await s.asRole(bea);

      expect(await s.rows(reveal, [org, connection])).toEqual([]);

      await s.asRole("anon");

      expect(await s.hint(reveal, [org, connection])).toMatch(
        /permission denied/u,
      );
    } finally {
      await s.close();
    }
  });
});
