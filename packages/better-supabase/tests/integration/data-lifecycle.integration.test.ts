import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type {
  LifecycleStorage,
  StorageEntry,
} from "../../src/blocks/data-lifecycle/index.ts";
import type { CredentialRef } from "../../src/credentials/index.ts";

import {
  createApiKeys,
  sqlTransport as apiKeysTransport,
} from "../../src/blocks/api-keys/index.ts";
import {
  createDataExporter,
  createDataLifecycle,
  createOrganizationPurger,
  sqlTransport,
} from "../../src/blocks/data-lifecycle/index.ts";
import { ok, AsyncResult } from "../../src/core/result.ts";
import {
  sqlTransport as credentialsTransport,
  vaultCredentials,
} from "../../src/credentials/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

/** An in-memory bucket store keyed by path. */
function memoryStorage() {
  const files = new Map<string, string>();

  const storage: LifecycleStorage = {
    from: () => ({
      upload: async (path, body) => {
        files.set(path, await body.text());

        return { data: { path }, error: null };
      },
      createSignedUrl: (path) =>
        Promise.resolve({
          data: { signedUrl: `https://storage.test/${path}` },
          error: null,
        }),
      list: (prefix = "") => {
        const entries = new Map<string, StorageEntry>();

        for (const path of files.keys()) {
          if (!path.startsWith(`${prefix}/`)) {
            continue;
          }

          const [name, ...rest] = path.slice(prefix.length + 1).split("/");
          entries.set(name!, {
            name: name!,
            id: rest.length > 0 ? null : path,
          });
        }

        return Promise.resolve({ data: [...entries.values()], error: null });
      },
      remove: (paths) => {
        for (const path of paths) {
          files.delete(path);
        }

        return Promise.resolve({ data: [], error: null });
      },
    }),
  };

  return { files, storage };
}

describe.skipIf(!live)("data lifecycle", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("exports a user's and an organization's rows to NDJSON files", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.rows(
        `create table if not exists public.bsb_test_lifecycle (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null,
           owner_id uuid,
           name text not null
         );`,
      );
      await s.install(
        ["organizations", "outbox", "settings", "comments", "data-lifecycle"],
        {
          modules: {
            "data-lifecycle": {
              options: {
                tables: {
                  "public.bsb_test_lifecycle": {
                    tenant: "organization_id",
                    user: "owner_id",
                  },
                },
              },
            },
          },
        },
      );
      const owner = await s.user("owner");
      const member = await s.user("member");
      const organization = await s.organization(owner, { member });
      await s.rows(
        "insert into public.bsb_test_lifecycle (organization_id, owner_id, name) select $1, $2, 'p' || g from generate_series(1, 3) g",
        [organization, member.id],
      );
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      await s.asRole(member);
      const mine = await lifecycle.requestExport().orThrow();

      expect(mine).toMatchObject({
        subject: "user",
        userId: member.id,
        status: "pending",
      });
      expect((await lifecycle.requestExport().orThrow()).id).toBe(mine.id);

      const denied = await lifecycle.requestExport({
        organizationId: organization,
      });

      expect(denied.ok ? undefined : denied.error.hint).toBe(
        "DATA_EXPORT_FORBIDDEN",
      );
      expect(
        (await lifecycle.exports().orThrow()).map((row) => row.id),
      ).toEqual([mine.id]);

      await s.asRole(owner);

      const theirs = await lifecycle
        .requestExport({ organizationId: organization })
        .orThrow();

      expect(theirs.subject).toBe("organization");

      await s.service();
      const memory = memoryStorage();

      const exporter = createDataExporter({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
        pageSize: 2,
        metadata: true,
      });

      const ready = await exporter.run({ exportId: mine.id }).orThrow();

      expect(ready.status).toBe("ready");
      expect(ready.expiresAt).toBeDefined();
      expect(ready.files).toContain(
        `${mine.id}/public.bsb_test_lifecycle.ndjson`,
      );

      const lines = memory.files
        .get(`${mine.id}/public.bsb_test_lifecycle.ndjson`)!
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line) as { name: string });

      expect(lines.map((row) => row.name).toSorted()).toEqual([
        "p1",
        "p2",
        "p3",
      ]);

      const memberships = memory.files.get(
        `${mine.id}/better_supabase.memberships.ndjson`,
      )!;

      expect(memberships).toContain(member.id);
      expect(memberships).not.toContain(owner.id);
      expect((await exporter.run({ exportId: mine.id })).ok).toBe(false);

      await exporter
        .sink()
        .send([
          {
            specversion: "1.0",
            id: "e1",
            source: "/t",
            type: "dev.better-supabase.data_export.requested",
            data: { exportId: theirs.id },
          },
        ]);

      const events = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where type like 'data_export.%' order by position",
      );

      expect(events.map((event) => event.type)).toEqual([
        "data_export.requested",
        "data_export.requested",
        "data_export.completed",
        "data_export.completed",
      ]);

      const organizationFile = memory.files.get(
        `${theirs.id}/better_supabase.memberships.ndjson`,
      )!;

      expect(organizationFile).toContain(owner.id);
      expect(organizationFile).toContain(member.id);

      // Every exported line fits the schema the exporter wrote next to it.
      const ajv = new Ajv2020({ strict: false });
      addFormats(ajv);
      let checked = 0;

      for (const [path, text] of memory.files) {
        if (!path.endsWith(".ndjson") || text === "") {
          continue;
        }

        const schema = memory.files.get(
          path.replace(/\.ndjson$/, ".schema.json"),
        );

        const validate = ajv.compile(JSON.parse(schema ?? "false"));

        for (const line of text.trim().split("\n")) {
          const fits = validate(JSON.parse(line));

          expect([path, fits, validate.errors]).toEqual([path, true, null]);

          checked += 1;
        }
      }

      expect(checked).toBeGreaterThan(5);

      await s.rows(
        "insert into storage.objects (bucket_id, name, metadata) values ('data-exports', $1, '{}')",
        [ready.files[0]],
      );

      const visible = () =>
        s.value<number>(
          "(select count(*)::int from storage.objects where bucket_id = 'data-exports')",
        );

      await s.asRole(member);

      expect(await visible()).toBe(1);

      const download = await createDataLifecycle({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
      })
        .download(mine.id)
        .orThrow();

      expect(download.files.map((file) => file.table)).toContain(
        "public.bsb_test_lifecycle",
      );

      await s.asRole(owner);

      expect(await visible()).toBe(0);
      expect((await lifecycle.download(mine.id)).ok).toBe(false);
    } finally {
      await s.close();
    }
  });

  it("exports incoming webhooks without secrets and purges them with the tenant", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "incoming-webhooks", "data-lifecycle"]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      await s.as(owner);

      const created = await s.value<{
        id: string;
        secret: string;
        token: string;
      }>(
        "better_supabase.create_incoming_webhook($1, 'Form', 'standard-webhooks')",
        [organization],
      );

      await s.value(
        "better_supabase.rotate_incoming_webhook_secret($1, interval '1 hour')",
        [created.id],
      );

      const vaultCount = () =>
        s.value<number>(
          "(select count(*)::int from vault.secrets where name like 'webhook-in:' || $1 || ':%')",
          [created.id],
        );

      expect(await vaultCount()).toBe(2);

      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      const requested = await lifecycle
        .requestExport({ organizationId: organization })
        .orThrow();

      await s.service();
      const memory = memoryStorage();

      const ready = await createDataExporter({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
      })
        .run({ exportId: requested.id })
        .orThrow();

      const path = `${requested.id}/better_supabase.incoming_webhooks.ndjson`;

      expect(ready.files).toContain(path);

      const [row] = memory.files
        .get(path)!
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line) as Record<string, unknown>);

      expect(row).toMatchObject({
        id: created.id,
        name: "Form",
        tenant: organization,
      });

      for (const column of [
        "token_hash",
        "secret",
        "secret_id",
        "previous_secret",
        "previous_secret_id",
      ]) {
        expect(row).not.toHaveProperty(column);
      }

      expect(memory.files.get(path)).not.toContain(created.secret);

      await s.rows(
        "insert into better_supabase.organization_deletions (tenant_id, purge_at) values ($1, now() - interval '1 minute')",
        [organization],
      );

      const purged = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [organization],
      );

      expect(purged.deleted["better_supabase.incoming_webhooks"]).toBe(1);
      expect(await vaultCount()).toBe(0);
    } finally {
      await s.close();
    }
  });

  it("purges expired exports' files and rows", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "data-lifecycle"]);
      const owner = await s.user("owner");

      const [expired, current] = await s.rows<{ id: string }>(
        `insert into better_supabase.data_exports (subject, user_id, status, files, expires_at) values
           ('user', $1, 'ready', '{x/a.ndjson}', now() - interval '1 day'),
           ('user', $1, 'ready', '{y/a.ndjson}', now() + interval '1 day')
         returning id`,
        [owner.id],
      );

      const memory = memoryStorage();
      memory.files.set("x/a.ndjson", "{}");
      memory.files.set("y/a.ndjson", "{}");
      await s.service();

      const purger = createOrganizationPurger({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
      });

      expect(await purger.purgeExports().orThrow()).toBe(1);
      expect([...memory.files.keys()]).toEqual(["y/a.ndjson"]);
      expect(
        (
          await s.rows<{ id: string }>(
            "select id from better_supabase.data_exports where id = any ($1)",
            [[expired!.id, current!.id]],
          )
        ).map((row) => row.id),
      ).toEqual([current!.id]);
    } finally {
      await s.close();
    }
  });

  it("anonymizes rows once their time is up, unless the condition holds", async () => {
    const s = await BlockSession.open(pool);
    const table = `public.bsb_candidates_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.client.query(`
        create table ${table} (
          id integer primary key,
          first_name text not null,
          email text,
          ended_at timestamptz,
          keep_until timestamptz,
          anonymized_at timestamptz
        );
        insert into ${table} (id, first_name, email, ended_at, keep_until) values
          (1, 'Ada', 'ada@example.test', now() - interval '200 days', null),
          (2, 'Bo', 'bo@example.test', now() - interval '200 days', now() + interval '1 day'),
          (3, 'Cy', 'cy@example.test', now() - interval '10 days', null),
          (4, 'Di', 'di@example.test', null, null),
          (5, 'Ed', 'ed@example.test', now() - interval '300 days', null);`);
      await s.install(["data-lifecycle"], {
        modules: {
          "data-lifecycle": {
            options: {
              anonymize: [
                {
                  table,
                  after: "180 days",
                  from: "ended_at",
                  unless: "{row}.keep_until > now()",
                  set: { first_name: "Anonymized", email: { sql: "null" } },
                  markedBy: "anonymized_at",
                },
              ],
            },
          },
        },
      });
      const owner = await s.user("owner");
      await s.as(owner);

      expect(await s.hint("better_supabase.anonymize_due()")).toBe(
        "DATA_ANONYMIZE_FORBIDDEN",
      );

      await s.service();

      const purger = createOrganizationPurger({
        transport: sqlTransport(s.sql),
      });

      expect(await purger.anonymizeDue({ limit: 1 }).orThrow()).toEqual({
        [table]: 1,
      });
      expect(await purger.anonymizeDue().orThrow()).toEqual({ [table]: 1 });
      expect(await purger.anonymizeDue().orThrow()).toEqual({ [table]: 0 });
      expect(
        await s.rows(
          `select id, first_name, email, anonymized_at is not null as anonymized from ${table} order by id`,
        ),
      ).toEqual([
        { id: 1, first_name: "Anonymized", email: null, anonymized: true },
        {
          id: 2,
          first_name: "Bo",
          email: "bo@example.test",
          anonymized: false,
        },
        {
          id: 3,
          first_name: "Cy",
          email: "cy@example.test",
          anonymized: false,
        },
        {
          id: 4,
          first_name: "Di",
          email: "di@example.test",
          anonymized: false,
        },
        { id: 5, first_name: "Anonymized", email: null, anonymized: true },
      ]);
    } finally {
      await s.close();
    }
  });

  it("purges an adopted tenant row last, retrying blocked tables", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.rows(
        `create table public.bsb_test_teams (id uuid primary key);
         create table public.bsb_test_projects (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null references public.bsb_test_teams (id) on delete restrict
         );
         create table public.bsb_test_tasks (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null,
           project_id uuid references public.bsb_test_projects (id) on delete set null,
           check (project_id is not null)
         );`,
      );
      await s.install(["memberships", "permissions", "data-lifecycle"], {
        modules: {
          "data-lifecycle": {
            options: {
              tenantRow: "public.bsb_test_teams.id",
              tables: {
                bsb_test_tasks: { tenant: "organization_id" },
                bsb_test_projects: { tenant: "organization_id" },
              },
            },
          },
        },
      });
      const team = crypto.randomUUID();
      await s.rows(
        `insert into public.bsb_test_teams values ($1);
         with p as (insert into public.bsb_test_projects (organization_id) values ($1) returning id)
         insert into public.bsb_test_tasks (organization_id, project_id) select $1, id from p;
         insert into better_supabase.organization_deletions (tenant_id, purge_at) values ($1, now() - interval '1 minute');`.replaceAll(
          "$1",
          `'${team}'`,
        ),
      );
      await s.service();

      const result = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [team],
      );

      expect(result.deleted).toMatchObject({
        "public.bsb_test_tasks": 1,
        "public.bsb_test_projects": 1,
      });
      expect(
        await s.value<number>(
          "(select count(*)::int from public.bsb_test_teams where id = $1)",
          [team],
        ),
      ).toBe(0);
      expect(
        await s.value<string | null>(
          "(select purged_at::text from better_supabase.organization_deletions where tenant_id = $1)",
          [team],
        ),
      ).not.toBeNull();
    } finally {
      await s.close();
    }
  });

  it("lets a member holding the cancelDelete permission cancel while the tenant is disabled", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "data-lifecycle"], {
        modules: {
          "data-lifecycle": { permissions: { cancelDelete: "members.read" } },
        },
      });
      const owner = await s.user("owner");
      const member = await s.user("member");
      const viewer = await s.user("viewer");
      const organization = await s.organization(owner, { member, viewer });
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      await s.asRole(owner);
      await lifecycle
        .requestOrganizationDeletion({
          organizationId: organization,
          options: { grace: "P7D" },
        })
        .orThrow();

      await s.asRole(viewer);

      const forbidden =
        await lifecycle.cancelOrganizationDeletion(organization);

      expect(forbidden.ok ? undefined : forbidden.error.hint).toBe(
        "ORGANIZATION_DELETION_FORBIDDEN",
      );

      await s.asRole(member);

      expect(
        (await lifecycle.cancelOrganizationDeletion(organization).orThrow())
          ?.cancelledAt,
      ).toBeDefined();
    } finally {
      await s.close();
    }
  });

  it("disables a tenant for the grace period, cancels and purges", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.rows(
        `create table if not exists public.bsb_test_lifecycle (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null,
           owner_id uuid,
           name text not null
         );
         create table if not exists public.bsb_test_purges (organization_id uuid);
         create or replace function public.on_organization_purge(tenant uuid)
         returns void language sql as $$ insert into public.bsb_test_purges values (tenant) $$;`,
      );
      await s.install(
        ["organizations", "outbox", "settings", "usage", "data-lifecycle"],
        {
          modules: {
            usage: { options: { history: true } },
            "data-lifecycle": {
              options: {
                tables: { bsb_test_lifecycle: { tenant: "organization_id" } },
              },
            },
          },
        },
      );
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const organization = await s.organization(owner, { admin, member });
      await s.rows(
        "insert into public.bsb_test_lifecycle (organization_id, name) values ($1, 'a'), ($1, 'b')",
        [organization],
      );
      await s.service();
      await s.rows(
        "select better_supabase.record_usage($1, 'api_calls', 2, null, 'test', null, $2)",
        [organization, owner.id],
      );
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      const disabled = async (): Promise<boolean> => {
        await s.service();

        return s.value<boolean>("better_supabase.tenant_disabled($1)", [
          organization,
        ]);
      };

      await s.asRole(admin);

      const forbidden = await lifecycle.requestOrganizationDeletion({
        organizationId: organization,
      });

      expect(forbidden.ok ? undefined : forbidden.error.hint).toBe(
        "ORGANIZATION_DELETION_FORBIDDEN",
      );

      await s.asRole(owner);

      const pending = await lifecycle
        .requestOrganizationDeletion({
          organizationId: organization,
          options: { grace: "P14D" },
        })
        .orThrow();

      expect(
        pending.purgeAfter.epochMilliseconds -
          pending.requestedAt.epochMilliseconds,
      ).toBe(14 * 24 * 3600 * 1000);
      expect(await disabled()).toBe(true);

      await s.asRole(member);

      expect(
        (await lifecycle.organizationDeletion(organization).orThrow())
          ?.organizationId,
      ).toBe(organization);
      expect(
        (
          await lifecycle
            .organizationDeletions([organization, crypto.randomUUID()])
            .orThrow()
        ).map((deletion) => deletion.organizationId),
      ).toEqual([organization]);

      const notMine = await lifecycle.cancelOrganizationDeletion(organization);

      expect(notMine.ok ? undefined : notMine.error.hint).toBe(
        "ORGANIZATION_DELETION_FORBIDDEN",
      );

      await s.asRole(outsider);

      expect(
        await lifecycle.organizationDeletion(organization).orThrow(),
      ).toBeUndefined();
      expect(
        await lifecycle.organizationDeletions([organization]).orThrow(),
      ).toEqual([]);

      await s.service();

      const purger = createOrganizationPurger({
        transport: sqlTransport(s.sql),
      });

      const early = await purger.purge(organization);

      expect(early.ok ? undefined : early.error.hint).toBe(
        "ORGANIZATION_DELETION_NOT_DUE",
      );
      expect(await purger.purgeDue().orThrow()).toEqual([]);

      await s.asRole(owner);

      expect(
        (await lifecycle.cancelOrganizationDeletion(organization).orThrow())
          ?.cancelledAt,
      ).toBeDefined();
      expect(await disabled()).toBe(false);

      await s.asRole(owner);

      expect(
        await lifecycle.cancelOrganizationDeletion(organization).orThrow(),
      ).toBeUndefined();

      await lifecycle
        .requestOrganizationDeletion({
          organizationId: organization,
          options: { grace: "0 seconds" },
        })
        .orThrow();

      expect(await disabled()).toBe(true);

      const memory = memoryStorage();
      memory.files.set(`${organization}/attachments/a1`, "x");
      memory.files.set(`${organization}/attachments/a2`, "y");
      memory.files.set("other/attachments/a3", "z");
      const cancelled: string[] = [];

      const purging = createOrganizationPurger({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
        buckets: ["attachments"],
        billing: {
          cancelSubscription: (id) =>
            AsyncResult.from(() => {
              cancelled.push(id);

              return Promise.resolve(ok(undefined));
            }),
        },
      });

      await s.service();

      const events = async (): Promise<readonly string[]> =>
        (
          await s.rows<{ type: string }>(
            "select type from better_supabase.outbox_events where type like 'organization.%' and tenant_id = $1 order by position",
            [organization],
          )
        ).map((event) => event.type);

      expect((await events()).slice(-3)).toEqual([
        "organization.deletion_requested",
        "organization.deletion_cancelled",
        "organization.deletion_requested",
      ]);

      const [purged] = await purging.purgeDue().orThrow();

      expect(purged).toMatchObject({
        organizationId: organization,
        removed: { attachments: 2 },
        deleted: {
          "public.bsb_test_lifecycle": 2,
          "better_supabase.memberships": 3,
          "better_supabase.usage_counters": 1,
          "better_supabase.usage_history": 1,
        },
      });
      expect(cancelled).toEqual([organization]);
      expect([...memory.files.keys()]).toEqual(["other/attachments/a3"]);
      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.organizations where id = $1)",
          [organization],
        ),
      ).toBe(0);
      expect(
        await s.value<number>(
          "(select count(*)::int from public.bsb_test_purges where organization_id = $1)",
          [organization],
        ),
      ).toBe(1);
      expect(await events()).toEqual([]);

      const [purgedEvent] = await s.rows<{
        organization_id: string | null;
        payload: { organizationId: string };
      }>(
        "select tenant_id, payload from better_supabase.outbox_events where type = 'organization.purged' and payload ->> 'organizationId' = $1",
        [organization],
      );

      expect(purgedEvent).toMatchObject({
        tenant_id: null,
        payload: { organizationId: organization },
      });
      expect(
        await s.hint("better_supabase.request_organization_deletion($1)", [
          organization,
        ]),
      ).toBe("ORGANIZATION_PURGED");
    } finally {
      await s.close();
    }
  });

  it("finds tenant tables by column, purges past restricting keys and lets platform staff delete", async () => {
    const s = await BlockSession.open(pool);
    const schema = `bsb_auto_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.rows(
        `create schema ${schema};
         create table ${schema}.projects (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null
         );
         create table ${schema}.tasks (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null,
           project_id uuid not null references ${schema}.projects (id) on delete restrict
         );
         create table ${schema}.tasks_archive (organization_id uuid not null);`,
      );
      await s.install(["organizations", "data-lifecycle"], {
        modules: {
          "data-lifecycle": {
            options: {
              autoTables: {
                schemas: [schema],
                exclude: [`${schema}.*_archive`],
              },
            },
            permissions: { deletePlatform: "platform.organizations.delete" },
          },
        },
      });
      const owner = await s.user("owner");
      const staff = await s.user("staff");
      const organization = await s.organization(owner);

      const [project] = await s.rows<{ id: string }>(
        `insert into ${schema}.projects (organization_id) values ($1) returning id`,
        [organization],
      );

      await s.rows(
        `insert into ${schema}.tasks (organization_id, project_id) values ($1, $2), ($1, $2)`,
        [organization, project!.id],
      );
      await s.rows(`insert into ${schema}.tasks_archive values ($1)`, [
        organization,
      ]);
      await s.service();

      const tables = await s.rows<{ name: string }>(
        "select name from better_supabase.data_lifecycle_tables() where subject = 'organization' and name like $1 order by name",
        [`${schema}.%`],
      );

      expect(tables.map((row) => row.name)).toEqual([
        `${schema}.projects`,
        `${schema}.tasks`,
      ]);

      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });
      await s.asRole(staff);

      expect(
        (
          await lifecycle.requestOrganizationDeletion({
            organizationId: organization,
          })
        ).ok,
      ).toBe(false);

      await s.asRole(staff, {
        platform_permissions: ["platform.organizations.delete"],
      });
      await lifecycle
        .requestOrganizationDeletion({
          organizationId: organization,
          options: { grace: "0 seconds" },
        })
        .orThrow();

      await s.service();

      const purged = await createOrganizationPurger({
        transport: sqlTransport(s.sql),
      })
        .purge(organization)
        .orThrow();

      expect(purged.deleted).toMatchObject({
        [`${schema}.projects`]: 1,
        [`${schema}.tasks`]: 2,
      });
      expect(
        await s.value<number>(
          `(select count(*)::int from ${schema}.tasks_archive)`,
        ),
      ).toBe(1);
      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.organizations where id = $1)",
          [organization],
        ),
      ).toBe(0);
    } finally {
      await s.close();
    }
  });

  it("writes CSV exports", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "settings", "data-lifecycle"]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      await s.rows(
        `insert into better_supabase.organization_settings (tenant_id, key, value)
         values ($1, 'note', '"=1+1, \\"quoted\\""'::jsonb)`,
        [organization],
      );
      await s.asRole(owner);
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      const requested = await lifecycle
        .requestExport({ organizationId: organization })
        .orThrow();

      await s.service();
      const memory = memoryStorage();

      const done = await createDataExporter({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
        format: "csv",
      })
        .run({ exportId: requested.id })
        .orThrow();

      const settings = done.files.find((file) =>
        file.endsWith("organization_settings.csv"),
      );

      expect(settings).toBeDefined();

      const csv = memory.files.get(settings!)!;
      const [header, row] = csv.split("\r\n");

      expect(header!.split(",")).toEqual(
        expect.arrayContaining(["tenant_id", "key", "value"]),
      );
      expect(row).toContain(`"'=1+1, ""quoted"""`);
    } finally {
      await s.close();
    }
  });

  it("purges a tenant's ledger while the append-only guard holds for everyone else", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "ledger", "data-lifecycle"]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      const other = await s.organization(await s.user("other"));
      await s.service();

      const post = async (tenant: string): Promise<string> => {
        const account = async (code: string): Promise<string> =>
          s.value<string>(
            "(better_supabase.open_ledger_account($1, 'credit', $2, $2, 'EUR', allow_negative => true) ->> 'id')",
            [tenant, code],
          );

        const from = await account("from");
        const to = await account("to");

        return s.value<string>(
          "(better_supabase.post_ledger_transaction($1, 'credit.grant', $2::jsonb) ->> 'id')",
          [
            tenant,
            JSON.stringify([
              { account: from, amount: "-100" },
              { account: to, amount: "100" },
            ]),
          ],
        );
      };

      const mine = await post(organization);
      const theirs = await post(other);

      const purgeOf = (tenant: string) =>
        s.client.query(
          "select set_config('better_supabase.purge_tenant', $1, true)",
          [tenant],
        );

      await purgeOf(organization);

      expect(
        await s.hint(
          "delete from better_supabase.ledger_entries where transaction_id = $1",
          [mine],
        ),
      ).toBe("LEDGER_APPEND_ONLY");

      await s.rows(
        "insert into better_supabase.organization_deletions (tenant_id, purge_at) values ($1, now() - interval '1 minute')",
        [organization],
      );

      expect(
        await s.hint(
          "update better_supabase.ledger_transactions set kind = 'changed' where id = $1",
          [mine],
        ),
      ).toBe("LEDGER_APPEND_ONLY");
      expect(
        await s.hint(
          "delete from better_supabase.ledger_entries where transaction_id = $1",
          [theirs],
        ),
      ).toBe("LEDGER_APPEND_ONLY");

      await s.as(owner);

      expect(
        await s.hint(
          "delete from better_supabase.ledger_entries where transaction_id = $1",
          [mine],
        ),
      ).toBe("LEDGER_APPEND_ONLY");

      await s.service();
      await purgeOf("");

      const purged = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [organization],
      );

      expect(purged.deleted).toMatchObject({
        "better_supabase.ledger_entries": 2,
        "better_supabase.ledger_transactions": 1,
        "better_supabase.ledger_accounts": 2,
      });
      expect(
        await s.value<string>(
          "current_setting('better_supabase.purge_tenant', true)",
        ),
      ).toBe("");
      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.ledger_entries where tenant_id = $1)",
          [other],
        ),
      ).toBe(2);
    } finally {
      await s.close();
    }
  });

  it("never exports API keys and still purges them with the tenant", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "api-keys", "data-lifecycle"]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      await s.as(owner);
      await createApiKeys({ transport: apiKeysTransport(s.sql) })
        .create({ name: "CI", organizationId: organization })
        .orThrow();

      const requested = await createDataLifecycle({
        transport: sqlTransport(s.sql),
      })
        .requestExport({ organizationId: organization })
        .orThrow();

      await s.service();
      const memory = memoryStorage();

      const ready = await createDataExporter({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
      })
        .run({ exportId: requested.id })
        .orThrow();

      expect(ready.files.some((file) => file.includes("api_keys"))).toBe(false);
      expect(
        await s.value<boolean>(
          "(select exported from better_supabase.data_lifecycle_tables() where subject = 'organization' and name = 'better_supabase.api_keys')",
        ),
      ).toBe(false);

      await s.rows(
        "insert into better_supabase.organization_deletions (tenant_id, purge_at) values ($1, now() - interval '1 minute')",
        [organization],
      );

      const purged = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [organization],
      );

      expect(purged.deleted["better_supabase.api_keys"]).toBe(1);
    } finally {
      await s.close();
    }
  });

  it("leaves credential refs out of exports and revokes the tenant's before the purge", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install([
        "organizations",
        "credentials",
        "connectors",
        "data-lifecycle",
      ]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      await s.service();

      const vault = vaultCredentials({
        transport: credentialsTransport(s.sql),
      });

      const key = crypto.randomUUID().slice(0, 8);

      const serverRef = {
        provider: "vault",
        secret: `lc-server-${key}`,
        tenant: organization,
      };

      const grantRef = {
        provider: "vault",
        secret: `lc-grant-${key}`,
        scope: "user",
        tenant: organization,
      };

      const foreignRef = { provider: "vault", secret: `lc-foreign-${key}` };
      const user = { type: "user" as const, id: owner.id };
      await vault.set(serverRef, "server-token", { subject: { type: "app" } });
      await vault.set(grantRef, "grant-token", { subject: user });
      await vault.set(foreignRef, "foreign-token", {
        subject: { type: "app" },
      });

      const [server] = await s.rows<{ id: string }>(
        `insert into better_supabase.connector_servers (tenant_id, name, url, auth_type, credential_ref)
         values ($1, 'Docs', 'https://mcp.test', 'header', $2), ($1, 'Wiki', 'https://wiki.test', 'header', $3)
         returning id`,
        [organization, serverRef, foreignRef],
      );

      await s.rows(
        "insert into better_supabase.connector_grants (user_id, server_id, tenant_id, credential_ref) values ($1, $2, $3, $4)",
        [owner.id, server!.id, organization, grantRef],
      );

      await s.asRole(owner);
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      const requested = await lifecycle
        .requestExport({ organizationId: organization })
        .orThrow();

      await s.service();
      const memory = memoryStorage();

      const ready = await createDataExporter({
        transport: sqlTransport(s.sql),
        storage: memory.storage,
      })
        .run({ exportId: requested.id })
        .orThrow();

      const exported = ready.files.filter((file) =>
        file.includes("connector_"),
      );

      expect(exported).toHaveLength(2);

      for (const file of exported) {
        expect(memory.files.get(file)).not.toContain("credential_ref");
        expect(memory.files.get(file)).not.toContain(key);
      }

      expect(
        await s.hint("better_supabase.organization_credential_refs($1)", [
          organization,
        ]),
      ).toBe("ORGANIZATION_DELETION_NOT_DUE");

      await s.rows(
        "insert into better_supabase.organization_deletions (tenant_id, purge_at) values ($1, now() - interval '1 minute')",
        [organization],
      );

      const purged = await createOrganizationPurger({
        transport: sqlTransport(s.sql),
        credentials: vault,
      })
        .purge(organization)
        .orThrow();

      expect(purged.credentials.revoked).toBe(2);
      expect(purged.credentials.unrevoked).toEqual([
        {
          table: "better_supabase.connector_servers",
          column: "credential_ref",
          ref: foreignRef,
          subject: { type: "app" },
          reason: "foreign",
        },
      ]);
      expect(purged.deleted).toMatchObject({
        "better_supabase.connector_servers": 2,
      });

      const token = async (
        ref: CredentialRef,
        subject: typeof user | { type: "app" },
      ): Promise<string | undefined> => {
        const result = await vault.getToken(ref, { subject });

        return result.ok ? result.data.token : result.error.kind;
      };

      expect(await token(serverRef, { type: "app" })).toBe("not_found");
      expect(await token(grantRef, user)).toBe("not_found");
      expect(await token(foreignRef, { type: "app" })).toBe("foreign-token");

      await vault.revoke(foreignRef, { subject: { type: "app" } }).orThrow();
    } finally {
      await s.close();
    }
  });
});
