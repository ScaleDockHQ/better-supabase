import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { lifecycleRows, readLifecycle } from "../../fixtures/lifecycle-rows.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const sqlOf = (
  names: readonly string[],
  options?: Readonly<Record<string, unknown>>,
  extra: Readonly<Record<string, unknown>> = {},
  ownTables: Readonly<Record<string, string>> = {},
): string =>
  renderBlocks(names, {
    modules: {
      ...(options ? { "data-lifecycle": { options } } : {}),
      ...extra,
    },
    ownTables,
  })
    .filter((file) => file.module === "data-lifecycle")
    .map((file) => file.contents)
    .join("\n");

/** The rows of `data_lifecycle_tables()` with these `options`. */
const rowsOf = (
  names: readonly string[],
  options?: Readonly<Record<string, unknown>>,
): Promise<readonly string[]> =>
  lifecycleRows(
    names,
    options ? { modules: { "data-lifecycle": { options } } } : {},
  );

describe("data-lifecycle module", () => {
  it("leaves share link token hashes out of exports", async () => {
    expect(await rowsOf(["data-lifecycle", "share-links"])).toContain(
      "user better_supabase.share_links.created_by -token_hash -password_hash",
    );
  });

  it("purges calendar events itself, so an app's restricting calendar foreign key holds no purge back", async () => {
    expect(await rowsOf(["data-lifecycle", "calendar"])).toContain(
      "organization better_supabase.calendar_events.tenant_id",
    );
  });

  it("cancels a deletion with the cancelDelete permission while the tenant is disabled", () => {
    expect(sqlOf(["organizations", "data-lifecycle"])).toContain(
      `coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)`,
    );

    const custom = renderBlocks(["data-lifecycle"], {
      modules: {
        "data-lifecycle": { permissions: { cancelDelete: "billing.manage" } },
      },
    })
      .filter((file) => file.module === "data-lifecycle")
      .map((file) => file.contents)
      .join("\n");

    expect(custom).toContain(
      "member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'billing.manage')",
    );
  });

  it("checks the owner through the tenant module's role lookup when access is custom", () => {
    const sql = sqlOf(["organizations", "data-lifecycle"], undefined, {
      permissions: { mode: "custom" },
    });

    expect(sql).toContain(
      `coalesce(better_supabase.organization_member_role(cancel_organization_deletion.tenant, auth.uid()) = 'owner', false)`,
    );

    const modules = {
      memberships: {
        tables: { memberships: "public.members" },
        columns: { memberships: { role: "role_id" } },
        options: {
          roleThrough: { table: "public.roles", id: "id", column: "name" },
        },
      },
    };

    const through = renderBlocks(["data-lifecycle"], {
      modules,
      ownTables: ownTablesOf(modules),
    })
      .filter((file) => file.module === "memberships")
      .map((file) => file.contents)
      .join("\n");

    expect(through).toMatch(
      /organization_member_role[\s\S]*?"public"\."roles"/,
    );
  });

  it("lists the tables of installed modules and creates the exports bucket", async () => {
    const sql = sqlOf(["data-lifecycle"]);
    const rows = await rowsOf(["data-lifecycle"]);

    expect(rows).toContain("user better_supabase.memberships.user_id");
    expect(rows.join("\n")).not.toContain("better_supabase.profiles");
    expect(sql).toContain("values ('data-exports', 'data-exports', false)");
    expect(sql).toContain("v_disabled := false;");
    expect(sql).toContain("'30 days'::interval");
    expect(sql).not.toContain("emit_event");
    expect(sql).toContain('"public"."on_organization_purge"');
  });

  it("adds every module's tables, keeps the audit trail and disables managed organizations", async () => {
    const names = [
      "organizations",
      "outbox",
      "audit",
      "profiles",
      "settings",
      "timeline",
      "attachments",
      "api-keys",
      "usage",
      "notifications",
      "data-lifecycle",
    ];

    const options = {
      bucket: "exports",
      grace: "14 days",
      exportTtl: "1 day",
      tables: {
        projects: { tenant: "organization_id", user: "owner_id" },
        "app.notes": { user: "author_id", purge: false },
      },
    };

    const sql = sqlOf(names, options);
    const rows = await rowsOf(names, options);

    for (const table of [
      "better_supabase.profiles",
      "better_supabase.user_settings",
      "better_supabase.timeline_entries",
      "better_supabase.attachments",
      "better_supabase.api_keys",
      "better_supabase.usage_quotas",
      "better_supabase.notification_recipients",
    ]) {
      expect(rows.some((row) => row.includes(` ${table}.`))).toBe(true);
    }

    for (const row of [
      "organization better_supabase.audit_events.tenant_id -old_record -new_record -impersonated_by -impersonation_reason -support_session_id no-purge",
      "organization public.projects.organization_id",
      "user public.projects.owner_id",
      "user app.notes.author_id no-purge",
    ]) {
      expect(rows).toContain(row);
    }

    expect(sql).toContain("values ('exports', 'exports', false)");
    expect(sql).toContain("'14 days'::interval");
    expect(sql).toContain("'1 day'::interval");
    expect(sql).toMatch(
      /update "better_supabase"."organizations" set "disabled_at"/,
    );
    expect(sql).toMatch(/delete from "better_supabase"."organizations"/);
    expect(sql).toMatch(/emit_event\('organization\.purged'/);
    expect(sql).toMatch(/emit_event\('data_export\.completed'/);
  });

  it("reads the tables from each module's lifecycle declarations", async () => {
    const rows = await rowsOf([
      "usage",
      "sso",
      "webhooks",
      "notifications",
      "data-lifecycle",
    ]);

    for (const row of [
      "organization better_supabase.usage_history.tenant_id",
      "user better_supabase.usage_history.actor_id",
      "organization better_supabase.sso_providers.tenant_id",
      "organization better_supabase.webhook_endpoints.tenant_id -credential_ref",
      "user better_supabase.notification_preferences.user_id",
      "organization better_supabase.webhook_endpoint_secrets.tenant_id no-export",
    ]) {
      expect(rows).toContain(row);
    }

    expect(rows.join("\n")).not.toContain("better_supabase.data_exports");

    expect(
      await lifecycleRows(["usage", "data-lifecycle"], {
        modules: { usage: { tables: { history: "app.usage_log" } } },
      }),
    ).toContain("organization app.usage_log.tenant_id");
  });

  it("lists users first, and a block after every block it requires", async () => {
    const rows = await rowsOf(["invoices", "usage", "data-lifecycle"]);

    const at = (table: string): number =>
      rows.findIndex((row) => row.startsWith(`organization ${table}.`));

    expect(rows.findLastIndex((row) => row.startsWith("user "))).toBeLessThan(
      rows.findIndex((row) => row.startsWith("organization ")),
    );
    expect(at("better_supabase.memberships")).toBeGreaterThan(-1);
    expect(at("better_supabase.memberships")).toBeLessThan(
      at("better_supabase.invoices"),
    );
  });

  it("disables the tenant through access.disabled.tenant when set", () => {
    const sql = sqlOf(["data-lifecycle"], undefined, {
      permissions: { disabled: { tenant: "public.teams.archived_at" } },
    });

    expect(sql).toContain(
      `update "public"."teams" set "archived_at" = coalesce("archived_at", now()) where "id" = request_organization_deletion.tenant
  returning "archived_at" into v_disabled_at;`,
    );
    expect(sql).toContain(`update "public"."teams" set "archived_at" = null`);
  });

  it("lifts only the disable its own request wrote when a deletion is cancelled", () => {
    const sql = sqlOf(["data-lifecycle"], undefined, {
      permissions: { disabled: { tenant: "public.teams.archived_at" } },
    });

    expect(sql).toContain(`"disabled_at" timestamptz`);
    expect(sql).toContain(
      `update "public"."teams" set "archived_at" = null where "id" = cancel_organization_deletion.tenant
      and (v_row."disabled_at" is null or "archived_at" = v_row."disabled_at");`,
    );
  });

  it.each([
    [{ bucket: "No" }, /lowercase letters/],
    [{ tables: [] }, /must be an object of table names/],
    [{ tables: { "a.b.c": { tenant: "x" } } }, /"table" or "schema.table"/],
    [{ tables: { projects: "x" } }, /must be an object/],
    [{ tables: { projects: { tenant: "Bad" } } }, /lowercase identifiers/],
    [{ tables: { projects: {} } }, /needs a user or a tenant column/],
  ])("rejects %j", (options, message) => {
    expect(() => sqlOf(["data-lifecycle"], options)).toThrow(message);
  });

  it("finds tables by column with autoTables, minus the explicit and excluded ones", () => {
    const sql = sqlOf(["data-lifecycle"], {
      tables: { "app.notes": { tenant: "team_id" } },
      autoTables: {
        schemas: ["public", "app"],
        user: "owner_id",
        exclude: ["public.*_log"],
      },
    });

    expect(sql).toContain("n.nspname in ('public', 'app')");
    expect(sql).toContain("a.attname = 'organization_id'");
    expect(sql).toContain("a.attname = 'owner_id'");
    expect(sql).toContain("not in ('app.notes')");
    expect(sql).toMatch(
      /not exists \([\s\S]*?from better_supabase\.block_manifests\(\)/,
    );
    expect(sql).toContain("like 'public.%\\_log'");
    expect(sql).toMatch(/returns table \(subject text[^$]*\nstable\n/);
    expect(sqlOf(["data-lifecycle"], { tables: "auto" })).toContain(
      "a.attname = 'organization_id'",
    );
    expect(() =>
      sqlOf(["data-lifecycle"], { autoTables: { schemas: ["Bad Schema"] } }),
    ).toThrow(/is not a schema name/);
    expect(() =>
      sqlOf(["data-lifecycle"], { autoTables: { tenant: 1 } }),
    ).toThrow(/lowercase column name/);
    expect(() => sqlOf(["data-lifecycle"], { autoTables: [] })).toThrow(
      /must be an object/,
    );
    expect(() =>
      sqlOf(["data-lifecycle"], { autoTables: { exclude: "x" } }),
    ).toThrow(/must be a list/);
  });

  it("appends the columns omitPattern matches to omit when the function runs", () => {
    const sql = sqlOf(["data-lifecycle"], {
      omitPattern: true,
      tables: { "app.notes": { tenant: "team_id", omit: ["body"] } },
    });

    expect(sql).toContain(
      "and a.attname ~* 'token|secret|_hash|password|api_key|license_key'",
    );
    expect(sql).toContain("and not a.attname = any(t.omit)");
    expect(sql).toContain("array['body']::text[]");
    expect(sql).toMatch(/returns table \(subject text[^$]*\nstable\n/);
    expect(sqlOf(["data-lifecycle"], { omitPattern: "^private_" })).toContain(
      "a.attname ~* '^private_'",
    );
    expect(sqlOf(["data-lifecycle"], { omitPattern: false })).not.toContain(
      "a.attname ~*",
    );
    expect(() => sqlOf(["data-lifecycle"], { omitPattern: "" })).toThrow(
      /omitPattern must be true or a Postgres regular expression/,
    );
  });

  it("purges the app's organization row and lets platform staff request deletion", () => {
    const sql = sqlOf(
      ["organizations", "data-lifecycle"],
      undefined,
      {
        organizations: { tables: { organizations: "public.teams" } },
        "data-lifecycle": {
          permissions: { deletePlatform: "platform.teams.delete" },
        },
      },
      { "public.teams": "app.sql" },
    );

    expect(sql).toContain(
      `delete from "public"."teams" where "id" = purge_organization.tenant;`,
    );
    expect(sql).toContain(
      "not (select coalesce(better_supabase.is_platform('platform.teams.delete'), false))",
    );
    expect(sql).toContain("ORGANIZATION_PURGE_BLOCKED");
  });

  it("writes anonymize_due from options.anonymize", () => {
    const empty = sqlOf(["data-lifecycle"]);

    expect(empty).toContain(
      '"better_supabase"."anonymize_due"(max_rows integer default 1000)',
    );
    expect(empty).not.toContain("v_max");
    expect(empty).toContain("hint = 'DATA_ANONYMIZE_FORBIDDEN'");

    const sql = sqlOf(["data-lifecycle"], {
      anonymize: [
        {
          table: "candidates",
          after: "180 days",
          from: "process_ended_at",
          unless: "{row}.pool_consent_until > now()",
          set: {
            first_name: "Anonymized",
            email: null,
            score: 0,
            active: false,
            phone_hash: { sql: "md5({row}.phone)" },
          },
          markedBy: "anonymized_at",
        },
      ],
    });

    expect(sql).toContain(`select r.ctid from "public"."candidates" r
    where r."anonymized_at" is null
      and r."process_ended_at" is not null
      and r."process_ended_at" <= now() - '180 days'::interval
      and not coalesce((r.pool_consent_until > now()), false)
    limit v_max
    for update skip locked`);
    expect(sql).toContain(
      `set "first_name" = 'Anonymized', "email" = null, "score" = 0, "active" = false, "phone_hash" = (md5(r.phone)), "anonymized_at" = now()`,
    );
    expect(sql).toContain(
      "v_done := v_done || jsonb_build_object('public.candidates', v_count);",
    );
  });

  it("checks the shape of options.anonymize", () => {
    const rule = {
      table: "candidates",
      after: "1 year",
      from: "ended_at",
      set: { email: null },
      markedBy: "anonymized_at",
    };

    const fails = (anonymize: unknown) => () =>
      sqlOf(["data-lifecycle"], { anonymize });

    expect(fails(rule)).toThrow(/must be a list/);
    expect(fails([{ ...rule, set: undefined }])).toThrow(/markedBy/);
    expect(fails([{ ...rule, set: {} }])).toThrow(/at least one column/);
    expect(fails([{ ...rule, from: "Ended" }])).toThrow(
      /anonymize\[0\]\.from must be a lowercase column name/,
    );
    expect(fails([{ ...rule, markedBy: undefined }])).toThrow(/markedBy/);
    expect(fails([{ ...rule, unless: "consent" }])).toThrow(
      /unless must be a condition on \{row\}/,
    );
    expect(fails([{ ...rule, set: { email: [1] } }])).toThrow(
      /set\.email must be a string/,
    );
    expect(fails([{ ...rule, set: { email: Number.NaN } }])).toThrow(
      /set\.email/,
    );
  });

  it("exports and purges incoming webhooks without their secrets", async () => {
    const names = ["data-lifecycle", "incoming-webhooks"];

    const options = {
      tables: { "app.keys": { tenant: "organization_id", omit: ["hash"] } },
    };

    const sql = sqlOf(names, options);
    const rows = await rowsOf(names, options);

    expect(rows).toContain(
      "organization better_supabase.incoming_webhooks.tenant -token_hash -secret -secret_id -previous_secret -previous_secret_id",
    );
    expect(rows).toContain("organization app.keys.organization_id -hash");
    expect(sql).toContain(
      "jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid)",
    );
    expect(sql).toContain("coalesce(v_table.omit, '{}')");
    expect(() =>
      sqlOf(["data-lifecycle"], {
        tables: { "app.keys": { tenant: "organization_id", omit: ["Bad"] } },
      }),
    ).toThrow(/omit must be a list/);
    expect(() =>
      sqlOf(["data-lifecycle"], {
        tables: { "app.keys": { tenant: "organization_id", export: "no" } },
      }),
    ).toThrow(/export must be true or false/);
    expect(() =>
      renderBlocks(["incoming-webhooks"], {
        modules: {
          "incoming-webhooks": { columns: { endpoints: { tenant: "org_id" } } },
        },
      }),
    ).toThrow(/can't be renamed/);
  });

  it("never exports API keys or invitation token hashes, and lets the app keep a table out of exports", async () => {
    const names = ["data-lifecycle", "api-keys", "invitations"];

    const options = {
      tables: {
        "app.secrets": { tenant: "organization_id", export: false },
        "better_supabase.invitations": {
          tenant: "organization_id",
          omit: ["token_hash", "email"],
        },
      },
    };

    const sql = sqlOf(names, options);
    const rows = await rowsOf(names, options);

    expect(rows).toContain(
      "organization better_supabase.api_keys.tenant_id no-export",
    );
    expect(rows).toContain(
      "organization app.secrets.organization_id no-export",
    );
    expect(
      rows.filter((row) =>
        row.startsWith("organization better_supabase.invitations."),
      ),
    ).toEqual([
      "organization better_supabase.invitations.organization_id -token_hash -email",
    ]);
    expect(sql).toContain(
      'where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null',
    );
    expect(sql).toContain(
      "t.name = data_export_rows.table_name and t.exported;",
    );
    expect(sql).toContain(
      "t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null",
    );

    expect(await rowsOf(["data-lifecycle", "invitations"])).toContain(
      "organization better_supabase.invitations.tenant_id -token_hash",
    );
  });

  it("leaves credential_refs out of exports and lists them for revocation before the purge", async () => {
    const names = [
      "data-lifecycle",
      "ai-keys",
      "connectors",
      "workflow-editor",
      "chat-sdk-state",
    ];

    const sql = sqlOf(names);
    const rows = await rowsOf(names);

    for (const row of [
      "organization better_supabase.ai_provider_keys.tenant_id -credential_ref",
      "organization better_supabase.connector_servers.tenant_id -credential_ref",
      "organization better_supabase.connector_grants.tenant_id -credential_ref",
      "user better_supabase.connector_grants.user_id -credential_ref",
      "organization better_supabase.workflow_credentials.tenant_id -credential_ref",
      "organization better_supabase.chat_installations.tenant_id -credential_ref no-purge",
    ]) {
      expect(rows).toContain(row);
    }

    const credentials = await readLifecycle(
      names,
      {},
      "select * from better_supabase.data_lifecycle_credentials()",
    );

    for (const [table, user_col] of [
      ["ai_provider_keys", null],
      ["connector_grants", "user_id"],
      ["workflow_credentials", null],
    ]) {
      expect(credentials).toContainEqual({
        name: `better_supabase.${String(table)}`,
        tbl: `"better_supabase"."${String(table)}"`,
        col: "credential_ref",
        user_col,
      });
    }

    expect(sql).toContain(
      'join "better_supabase"."data_lifecycle_tables"() t on t.subject = \'organization\' and t.name = c.name and t.purge',
    );
    expect(sql).toContain(
      "''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text)",
    );
    expect(sql).toContain("hint = 'ORGANIZATION_DELETION_NOT_DUE'");
    expect(sql).toContain(
      'grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;',
    );
    expect(
      await readLifecycle(
        ["data-lifecycle"],
        {},
        "select * from better_supabase.data_lifecycle_credentials()",
      ),
    ).toEqual([]);
  });

  it("leaves the audit snapshots and impersonation details out of exports", async () => {
    expect(await rowsOf(["data-lifecycle", "audit"])).toContain(
      "user better_supabase.audit_events.actor_id -old_record -new_record -impersonated_by -impersonation_reason -support_session_id no-purge",
    );
  });

  describe("request_subject_export", () => {
    const subjectSql = (
      names: readonly string[],
      layout: Omit<Parameters<typeof renderBlocks>[1], "modules"> = {},
    ): string =>
      renderBlocks(names, { modules: {}, ...layout })
        .filter((file) => file.module === "data-lifecycle")
        .map((file) => file.contents)
        .join("\n");

    const SUBJECTS = {
      chart: {
        table: "public.charts",
        idType: "uuid",
        permissions: { manage: "charts.manage" },
      },
      note: { table: "public.notes" },
    } as const;

    /** The tables `request_subject_export` reads rows of a record from. */
    const recordTables = async (names: readonly string[]) =>
      (
        await readLifecycle<{ readonly name: string }>(
          names,
          { modules: {}, subjects: SUBJECTS },
          "select t.value ->> 'name' as name from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t where t.value ? 'record'",
        )
      ).map((row) => row.name);

    it("reads each subject type's record and the rows that point at it", async () => {
      const sql = subjectSql(["subjects", "comments", "data-lifecycle"], {
        subjects: SUBJECTS,
      });

      expect(sql).toContain(
        `create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')`,
      );
      expect(sql).toContain(`when 'chart' then`);
      expect(sql).toContain(`from "public"."charts" s where`);
      expect(sql).toContain("v_reveal := 'charts_reveal';");
      expect(sql).toContain(`when 'note' then`);
      expect(sql).toContain(
        "v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);",
      );
      expect(
        await recordTables(["subjects", "comments", "data-lifecycle"]),
      ).toContain("better_supabase.conversations");
      expect(sql).toContain(
        'create table "better_supabase"."data_export_contents"',
      );
    });

    it("skips a managed table whose configuration leaves its subject columns out", async () => {
      const tables = await recordTables([
        "subjects",
        "calendar",
        "data-lifecycle",
      ]);

      expect(tables).toContain("better_supabase.calendar_events");
      expect(tables).not.toContain("better_supabase.calendar_attendees");
    });

    it("lets the record's manage action stand in for the export permission", () => {
      const sql = subjectSql(["subjects", "data-lifecycle"], {
        subjects: SUBJECTS,
      });

      expect(sql).toContain(
        `request_subject_export.subject_type in ('chart') and coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'manage'), false)`,
      );
      expect(sql).not.toContain("subject_type in ('chart', 'note')");
    });

    it("checks a personal record's export action instead of the tenant's export permission", () => {
      const sql = subjectSql(["subjects", "data-lifecycle"], {
        subjects: {
          ...SUBJECTS,
          thread: {
            table: "public.threads",
            idType: "uuid",
            permissions: { export: { owner: "owner_id" } },
          },
        },
      });

      expect(sql).toContain(
        `when request_subject_export.subject_type in ('thread') then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'export'), false)`,
      );
    });

    it("needs the record's read action on top of the export permission", () => {
      const sql = subjectSql(["subjects", "data-lifecycle"], {
        subjects: {
          ...SUBJECTS,
          invoice: {
            table: "public.invoices",
            idType: "uuid",
            permissions: { read: "invoices.read" },
          },
        },
      });

      expect(sql).toContain(
        `when 'invoice' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)`,
      );
    });

    it("exports a conversation or message only to a caller who reads the conversation", () => {
      const sql = subjectSql(["subjects", "messaging", "data-lifecycle"], {
        subjects: {
          ...SUBJECTS,
          conversation: {
            table: "better_supabase.conversations",
            idType: "uuid",
            tenant: "tenant_id",
          },
          message: {
            table: "better_supabase.messages",
            idType: "uuid",
            tenant: "tenant_id",
          },
        },
      });

      expect(sql).toContain(
        `when 'conversation' then coalesce("better_supabase"."can_conversation"((request_subject_export.subject_id)::uuid, 'read'), false)`,
      );
      expect(sql).toContain(
        `when 'message' then exists (select 1 from "better_supabase"."messages" m where m."id" = (request_subject_export.subject_id)::uuid and coalesce("better_supabase"."can_conversation"(m."conversation_id", 'read'), false))`,
      );
    });

    it("leaves the export omissions and credential columns out of the record's row", () => {
      const sql = subjectSql(["subjects", "data-lifecycle"], {
        subjects: SUBJECTS,
      });

      expect(sql).toContain(
        `- array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');`,
      );
    });

    it("refuses every record without the subjects module's manage check", () => {
      const sql = subjectSql(["data-lifecycle"], { subjects: SUBJECTS });

      expect(sql).not.toContain("can_subject(");
      expect(sql).toContain("DATA_EXPORT_FORBIDDEN");
    });

    it("strips sealed columns the reveal function returns instead of exporting ciphertext", () => {
      const sql = subjectSql(["subjects", "data-lifecycle"], {
        subjects: SUBJECTS,
      });

      expect(sql).toContain(
        "v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);",
      );
    });

    it("renders a refusing stub when the app's exports table has no subject columns", () => {
      const sql = renderBlocks(["data-lifecycle"], {
        modules: {
          "data-lifecycle": {
            tables: { exports: "public.data_exports" },
            columns: { exports: { subjectType: null, subjectId: null } },
          },
        },
        ownTables: { "public.data_exports": "supabase/schemas/exports.sql" },
        subjects: SUBJECTS,
      })
        .filter((file) => file.module === "data-lifecycle")
        .map((file) => file.contents)
        .join("\n");

      expect(sql).toContain(
        "The exports table has no subject_type and subject_id columns",
      );
      expect(sql).not.toContain("data_export_contents");
    });
  });

  describe("data subject requests", () => {
    const sql = sqlOf(["data-lifecycle"]);

    it("creates the request table and locks it", () => {
      expect(sql).toContain(
        'create table "better_supabase"."data_subject_requests"',
      );
      expect(unnamedChecks(sql)).toContain(
        `"kind" text not null check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection'))`,
      );
      expect(sql).toContain(
        'alter table "better_supabase"."data_subject_requests" enable row level security;',
      );
    });

    it("sets the due date one month after receipt and extends it once to three months", () => {
      expect(sql).toContain("now(), now() + interval '1 month'");
      expect(sql).not.toContain("interval '30 days')");
      expect(sql).toContain(`x."received_at" + interval '3 months'`);
      expect(sql).toContain("the due date was already extended once");
    });

    it("fulfils access and portability through the record export and refuses an erasure under a hold", () => {
      expect(sql).toContain(
        `"better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson')`,
      );
      expect(sql).toContain(
        `"better_supabase"."is_held"('data_subject_request', v_row."tenant_id"::text)`,
      );
      expect(sql).toContain("verify the requester''s identity first");
    });

    it("restricts a record on a fulfilled restriction and lifts it only after the subject was told", () => {
      expect(sql).toContain(
        `"restricted_at" = case when x."kind" = 'restriction' then now() end`,
      );
      expect(sql).toContain(
        'create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)',
      );
      expect(sql).toContain(
        "lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now()",
      );
      expect(sql).toContain("hint = 'DSAR_NOT_NOTIFIED'");
      expect(sql).toContain(
        `check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))`,
      );
    });

    it("refuses an erasure of a restricted record", () => {
      expect(sql).toContain(
        `"better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id")`,
      );
      expect(sql).toContain("hint = 'DSAR_RESTRICTED'");
      expect(sql).toContain(
        'grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;',
      );
    });

    it("keeps the workflow from anonymous callers", () => {
      expect(sql).toContain(
        'revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;',
      );
    });
  });
});
