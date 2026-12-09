import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../app-columns.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$
  select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex')
$$;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$
  select sha256(convert_to(data, 'UTF8'))
$$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const EVIDENCE: AnyBlocksConfig = {
  quotes: {
    options: {
      workingCopy: true,
      extraColumns: {
        terms_version: "text",
        signature_hash: "text",
        project_code: "text",
      },
      decisionFields: ["terms_version", "signature_hash"],
    },
  },
};

const DEFAULTS: AnyBlocksConfig = {
  quotes: {
    options: {
      resend: true,
      extraColumns: {
        terms_version: "text not null default 'v1'",
        consent: "text default 'none' not null check (consent <> '')",
        signature_hash: "text",
      },
      decisionFields: ["terms_version", "consent"],
    },
  },
};

const LOG = `
create table public.quote_updates (old_status text, new_status text, terms_version text, signature_hash text);
create or replace function public.log_quote_update() returns trigger language plpgsql as $$
begin
  insert into public.quote_updates values (old.status::text, new.status::text, new.terms_version, new.signature_hash);
  return null;
end;
$$;
create trigger log_quote_update after update on better_supabase.quotes
for each row execute function public.log_quote_update();
create table public.accepted_evidence (terms_version text);
create or replace function public.after_quote_accept(quote uuid) returns void language sql as $$
  insert into public.accepted_evidence select q.terms_version from better_supabase.quotes q where q.id = quote
$$;
`;

const BOOT = { timeout: 60_000 };

/**
 * One database per config: the quotes schema, its data and the logging trigger
 * are applied once, and each test runs its block in a transaction that is
 * rolled back, so the tests share the boot and not their rows.
 */
function database(modules: AnyBlocksConfig): {
  readonly run: (check: string) => Promise<void>;
} {
  let connection: PgliteConnection | undefined;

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

    const files = renderBlocks(["quotes"], { modules });

    await migrateLite(connection, [
      ROLES,
      PGCRYPTO,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(LOG);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  return {
    run: async (check) => {
      const driver = connection?.driver;

      if (!driver) {
        throw new Error("the database did not boot");
      }

      await driver.exec("begin");

      try {
        await driver.exec(check);
      } finally {
        await driver.exec("rollback");
      }
    },
  };
}

const sqlOf = (modules: AnyBlocksConfig): string =>
  renderBlocks(["quotes"], { modules })
    .filter((file) => file.module === "quotes")
    .map((file) => file.contents)
    .join("\n");

const sentQuote = `v_id := (better_supabase.create_quote('${TENANT}', '{"title": "Website", "currency": "EUR", "fields": {"project_code": "P-1"}}'::jsonb,
    '[{"description": "Design", "unitAmount": "5000"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_id);`;

describe("quote decision fields", BOOT, () => {
  const evidence = database(EVIDENCE);

  it("writes the evidence with the decision in one update that the accept hook sees", async () => {
    await expect(
      evidence.run(
        `do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  ${sentQuote}
  update better_supabase.quotes set title = 'Website v2', unpublished_changes = true where id = v_id;
  delete from public.quote_updates;
  perform better_supabase.decide_quote(v_id, 'accepted', null, 'Ann', null, null, '{"terms_version": "v3"}'::jsonb);
  if (select count(*) from public.quote_updates where terms_version is not null) <> 1
    or (select new_status from public.quote_updates where terms_version is not null) <> 'accepted'
    or exists (select 1 from public.quote_updates where terms_version is null and new_status = 'accepted') then
    raise exception 'updates %', (select jsonb_agg(u) from public.quote_updates u);
  end if;
  if (select (terms_version, signature_hash, project_code, title) from better_supabase.quotes where id = v_id)
    is distinct from ('v3'::text, null::text, 'P-1'::text, 'Website'::text) then
    raise exception 'quote %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
  end if;
  if (select terms_version from public.accepted_evidence) is distinct from 'v3' then
    raise exception 'after_quote_accept saw %', (select jsonb_agg(e) from public.accepted_evidence e);
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("keeps decision fields out of the published snapshot and clears them on a new decision", async () => {
    await expect(
      evidence.run(
        `do $$
declare
  v_id uuid;
  v_snapshot jsonb;
begin
  ${SERVICE}
  ${sentQuote}
  perform better_supabase.decide_quote(v_id, 'changes_requested', 'cheaper', 'Ann', null, null, '{"terms_version": "v1", "signature_hash": "abc"}'::jsonb);
  perform better_supabase.revise_quote(v_id);
  update better_supabase.quotes set terms_version = 'stale' where id = v_id;
  perform better_supabase.send_quote(v_id);
  select v.snapshot into v_snapshot from better_supabase.quote_versions v where v.quote_id = v_id order by v.revision desc limit 1;
  if v_snapshot ? 'terms_version' or v_snapshot ? 'signature_hash' or (v_snapshot -> 'fields') ? 'terms_version'
    or (v_snapshot -> 'fields') ->> 'project_code' <> 'P-1' then
    raise exception 'snapshot %', v_snapshot;
  end if;
  if (select terms_version from better_supabase.quotes where id = v_id) is not null then
    raise exception 'sending kept the old evidence';
  end if;
  perform better_supabase.decide_quote(v_id, 'rejected', 'no', 'Ann', null, null, '{"signature_hash": "def"}'::jsonb);
  if (select (terms_version, signature_hash) from better_supabase.quotes where id = v_id)
    is distinct from (null::text, 'def'::text) then
    raise exception 'rejection %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("keeps decision fields out of create, update and variants, and clears them on the customer's own answer", async () => {
    await expect(
      evidence.run(
        `do $$
declare
  v_id uuid;
  v_token text;
  v_variant uuid;
begin
  ${SERVICE}
  v_id := (better_supabase.create_quote('${TENANT}', '{"title": "Website", "currency": "EUR", "fields": {"project_code": "P-1", "terms_version": "forged"}}'::jsonb,
    '[{"description": "Design", "unitAmount": "5000"}]'::jsonb) ->> 'id')::uuid;
  if (select terms_version from better_supabase.quotes where id = v_id) is not null then
    raise exception 'create wrote a decision field';
  end if;
  update better_supabase.quotes set terms_version = 'preset' where id = v_id;
  v_variant := (better_supabase.create_quote_variant(v_id, 'Option B') ->> 'id')::uuid;
  if (select terms_version from better_supabase.quotes where id = v_variant) is not null then
    raise exception 'a variant copied a decision field';
  end if;
  v_token := better_supabase.send_quote(v_id) ->> 'token';
  update better_supabase.quotes set terms_version = 'preset' where id = v_id;
  perform better_supabase.update_quote(v_id, '{"fields": {"terms_version": "forged", "project_code": "P-2"}}'::jsonb);
  if (select (terms_version, project_code) from better_supabase.quotes where id = v_id)
    is distinct from ('preset'::text, 'P-2'::text) then
    raise exception 'update %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
  end if;
  perform better_supabase.respond_to_quote(v_token, 'accepted', 'Ann', null);
  if (select (status::text, terms_version) from better_supabase.quotes where id = v_id)
    is distinct from ('accepted'::text, null::text) then
    raise exception 'response %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses a field the config doesn't list", async () => {
    await expect(
      evidence.run(
        `do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  ${sentQuote}
  perform better_supabase.decide_quote(v_id, 'accepted', null, 'Ann', null, null, '{"project_code": "P-2"}'::jsonb);
end;
$$;`,
      ),
    ).rejects.toThrow(/decisionFields/);
  });

  describe("with defaults on its decision fields", () => {
    const defaults = database(DEFAULTS);

    it("resets a not null decision field with a default to that default", async () => {
      await expect(
        defaults.run(
          `do $$
  declare
    v_id uuid;
    v_token text;
  begin
    ${SERVICE}
    ${sentQuote}
    if (select (terms_version, consent) from better_supabase.quotes where id = v_id)
      is distinct from ('v1'::text, 'none'::text) then
      raise exception 'insert %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
    end if;
    perform better_supabase.decide_quote(v_id, 'changes_requested', 'cheaper', 'Ann', null, null, '{"terms_version": "v3", "consent": "it''s signed"}'::jsonb);
    if (select (terms_version, consent) from better_supabase.quotes where id = v_id)
      is distinct from ('v3'::text, 'it''s signed'::text) then
      raise exception 'decision %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
    end if;
    perform better_supabase.revise_quote(v_id);
    v_token := better_supabase.send_quote(v_id) ->> 'token';
    if (select (terms_version, consent) from better_supabase.quotes where id = v_id)
      is distinct from ('v1'::text, 'none'::text) then
      raise exception 'send %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
    end if;
    perform better_supabase.decide_quote(v_id, 'changes_requested', 'again', 'Ann', null, null, '{"consent": null}'::jsonb);
    if (select (terms_version, consent) from better_supabase.quotes where id = v_id)
      is distinct from ('v1'::text, 'none'::text) then
      raise exception 'absent keys %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
    end if;
    perform better_supabase.revise_quote(v_id);
    v_token := better_supabase.send_quote(v_id) ->> 'token';
    update better_supabase.quotes set terms_version = 'preset' where id = v_id;
    perform better_supabase.respond_to_quote(v_token, 'accepted', 'Ann', null);
    if (select (status::text, terms_version) from better_supabase.quotes where id = v_id)
      is distinct from ('accepted'::text, 'v1'::text) then
      raise exception 'response %', (select to_jsonb(q) from better_supabase.quotes q where id = v_id);
    end if;
  end;
  $$;`,
        ),
      ).resolves.toBeUndefined();
    });
  });

  it("refuses a not null decision field without a default", () => {
    expect(() =>
      sqlOf({
        quotes: {
          options: {
            extraColumns: { terms_version: "text not null" },
            decisionFields: ["terms_version"],
          },
        },
      }),
    ).toThrow(/"terms_version" is declared not null without a default/);
  });

  it("drops the earlier decide_quote overloads, the API wrappers too, when it reruns", () => {
    const sql = renderBlocks(["quotes"], {
      rerunnable: true,
      modules: { quotes: { api: "api" } },
    })
      .map((file) => file.contents)
      .join("\n");

    for (const schema of ['"better_supabase"', '"api"']) {
      expect(sql).toContain(
        `drop function if exists ${schema}."decide_quote"(uuid, text, text, text, jsonb, jsonb);`,
      );
    }
  });

  it("refuses a decision field that is not an extra column, and needs no option", () => {
    expect(() =>
      sqlOf({ quotes: { options: { decisionFields: ["signed_at"] } } }),
    ).toThrow(
      /"signed_at" is not a column your schema files add to the quotes table; for a quotes table your app creates, list the column in the table's `@bsb fields` comment/,
    );
    expect(sqlOf({})).toContain(
      '"decide_quote"(uuid, text, text, text, jsonb, jsonb, jsonb)',
    );
  });
});
