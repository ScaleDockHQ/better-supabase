import { describe, expect, it } from "vitest";

import { driveSubject } from "../../../src/blocks/drive/subject.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";

const sqlOf = (
  layout: Parameters<typeof renderBlocks>[1] = {},
  blocks: readonly string[] = [],
): string =>
  renderBlocks(["custom-fields", ...blocks], layout)
    .filter((file) => file.module === "custom-fields")
    .map((file) => file.contents)
    .join("\n");

describe("custom-fields module", () => {
  it("appends a rank key per tenant and entity on a new definition", () => {
    const sql = sqlOf();

    expect(sql).toContain(`"rank" text collate "C" not null default 'V',`);
    expect(sql).toContain(
      `where d."tenant_id" = upsert_field_definition.tenant and d."entity" = upsert_field_definition.entity;`,
    );
    expect(sql).toContain(`do update set "label" = excluded."label"`);
    expect(sql).not.toMatch(/do update set[^\n]*"rank"/);
    expect(sql).toContain(
      `"rank_field_definition"(definition uuid, rank text)`,
    );
    expect(sql).not.toContain("position");
  });

  it("replaces a value that is set again and seals it once", () => {
    const sql = sqlOf();

    expect(sql).toContain("#variable_conflict use_column");
    expect(sql).toContain(
      `on conflict ("tenant_id", "subject_type", "subject_id", "definition_id")`,
    );

    expect(sql).toContain(`do update set "value_text" = excluded."value_text"`);
  });

  it("adds the legal entity to the key of a per-entity value", () => {
    const sql = sqlOf({}, ["legal-entities"]);

    expect(sql).toContain(
      `"definition_id", (coalesce(legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid)))`,
    );
  });

  it("updates and deletes a value by its id", () => {
    const sql = sqlOf();

    expect(sql).toContain(`"update_field_value"(value_id uuid, value text)`);

    expect(sql).toContain(`"delete_field_value"(value_id uuid)`);
    expect(sql).toContain(
      `delete from "better_supabase"."field_values" where "id" = delete_field_value.value_id;`,
    );

    expect(
      sqlOf({
        modules: { "custom-fields": { options: { layout: "inline" } } },
      }),
    ).toContain(`"update_field_value"(value_id uuid, value text)`);
  });

  it("has no rank in the inline layout", () => {
    const sql = sqlOf({
      modules: { "custom-fields": { options: { layout: "inline" } } },
    });

    expect(sql).not.toContain("rank_field_definition");
    expect(sql).not.toContain(`"rank"`);
  });

  it("encrypts and decrypts text values with the field-encryption block", () => {
    const sql = sqlOf({}, ["field-encryption"]);

    expect(sql).toContain(`"encrypted" boolean not null default false,`);
    expect(sql).toContain(`"encrypt_field_definition"(definition uuid)`);
    expect(sql).toContain(
      `then "better_supabase"."field_encrypt"('tenant:' || set_field_value.tenant::text, set_field_value.value)`,
    );
    expect(sql).toContain(
      `case when coalesce(d."encrypted", false) then "better_supabase"."field_open"(v_key, v."value_text")`,
    );
    expect(sql).not.toContain("audit_event");
  });

  it("stores plaintext without the field-encryption block", () => {
    const sql = sqlOf();

    expect(sql).not.toContain("encrypt_field_definition");
    expect(sql).not.toContain("field_open");
  });

  it("adds the encrypted flag to the app's definitions table", () => {
    const overApp = (columns: Record<string, Record<string, null>> = {}) => {
      const modules = {
        "custom-fields": {
          tables: {
            definitions: "app.field_definitions",
            options: "app.field_options",
            values: "app.field_values",
          },
          columns,
        },
      };

      return sqlOf({ modules, ownTables: ownTablesOf(modules) });
    };

    expect(overApp()).toContain(
      `alter table "app"."field_definitions" add column if not exists "encrypted" boolean not null default false;`,
    );
    expect(overApp()).not.toContain(
      `create table if not exists "app"."field_definitions"`,
    );
    expect(overApp({ definitions: { encrypted: null } })).not.toContain(
      `"encrypted"`,
    );
  });

  it("archives, restores and purges a field definition", () => {
    const sql = sqlOf();

    expect(sql).toContain(`add column "archived_at" timestamptz;`);
    expect(sql).toContain(`"archive_field_definition"(definition uuid)`);
    expect(sql).toContain(`"restore_field_definition"(definition uuid)`);
    expect(sql).toContain(`"purge_field_definition"(definition uuid)`);
    expect(sql).toContain("include_archived boolean default false");
    expect(sql).toContain("CUSTOM_FIELD_ARCHIVED");
    expect(sql).not.toContain("delete_field_definition");
  });

  it("checks a record type's write permission on a field write when it declares no fields key", () => {
    const sql = sqlOf(
      {
        subjects: {
          employee: {
            table: "public.employees",
            idType: "uuid",
            permissions: { write: "person.update" },
          },
          product: {
            table: "public.products",
            idType: "uuid",
            permissions: { write: "product.update", fields: "product.fields" },
          },
        },
      },
      ["subjects"],
    );

    expect(sql).toContain(
      `when 'employee' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'write'), false)`,
    );
    expect(sql).toContain(
      `when 'product' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'fields'), false)`,
    );
  });

  it("refuses value writes on a record type without a write check", () => {
    const sql = sqlOf(
      {
        subjects: {
          expense: { table: "public.expenses", idType: "uuid" },
          product: {
            table: "public.products",
            idType: "uuid",
            permissions: { write: "product.update" },
          },
        },
      },
      ["subjects"],
    );

    expect(sql).toContain(`    else false
  end) then
    raise exception 'not allowed to set fields on this record'`);
    expect(sql).not.toContain(`when 'expense'`);
    expect(sql).toContain(
      `if not (auth.role() = 'service_role' or case v_type
    when 'product' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'write'), false)
    else false
  end) then
    raise exception 'not allowed to delete fields on this record'`,
    );
    expect(sqlOf()).toContain(
      `if not (auth.role() = 'service_role' or false) then
    raise exception 'not allowed to set fields on this record'`,
    );
  });

  it("checks the key valueWrite maps a record type to, and its fallback for the others", () => {
    const sql = sqlOf(
      {
        subjects: { expense: { table: "public.expenses", idType: "uuid" } },
        modules: {
          "custom-fields": {
            options: {
              valueWrite: { expense: "expense.update", "*": "records.write" },
            },
          },
        },
      },
      ["subjects"],
    );

    expect(sql).toContain(
      `when 'expense' then coalesce(better_supabase.can('tenant', set_field_value.tenant, 'expense.update'), false)
    else coalesce(better_supabase.can('tenant', set_field_value.tenant, 'records.write'), false)`,
    );
    expect(sql).toContain(
      `when 'expense' then coalesce(better_supabase.can('tenant', v_tenant, 'expense.update'), false)`,
    );
  });

  it("refuses a valueWrite entry for a type can_subject already checks", () => {
    expect(() =>
      sqlOf(
        {
          subjects: {
            product: {
              table: "public.products",
              idType: "uuid",
              permissions: { write: "product.update" },
            },
          },
          modules: {
            "custom-fields": {
              options: { valueWrite: { product: "product.update" } },
            },
          },
        },
        ["subjects"],
      ),
    ).toThrow(/valueWrite\.product: recordTypes\.product\.permissions/);
    expect(() =>
      sqlOf({
        modules: { "custom-fields": { options: { valueWrite: ["x"] } } },
      }),
    ).toThrow(/valueWrite must be an object/);
  });

  it("keeps a sensitive field sensitive for a caller without its sensitive key", () => {
    const sql = sqlOf();
    const start = sql.indexOf(`"upsert_field_definition"(tenant uuid`);
    const upsert = sql.slice(start, sql.indexOf("$$;", start));

    expect(upsert).toContain(
      "only a holder of the sensitive permission may make a field not sensitive",
    );
    expect(upsert).toContain(
      `coalesce(d."permission", 'custom_fields.read_sensitive')`,
    );
  });

  it("purges with the manage key unless the app names a purge key", () => {
    const purgeCheck = (sql: string): string => {
      const start = sql.indexOf(`"purge_field_definition"(definition uuid)`);

      return sql.slice(start, sql.indexOf("$$;", start));
    };

    const renamed = sqlOf({
      modules: {
        "custom-fields": { permissions: { manage: "customFields.manage" } },
      },
    });

    expect(purgeCheck(renamed)).toContain("'customFields.manage'");
    expect(purgeCheck(renamed)).not.toContain("'custom_fields.manage'");

    const named = sqlOf({
      modules: {
        "custom-fields": {
          permissions: {
            manage: "customFields.manage",
            purge: "customFields.purge",
          },
        },
      },
    });

    expect(purgeCheck(named)).toContain("'customFields.purge'");
  });

  it("has no archive in the inline layout or over a table without archivedAt", () => {
    const inline = sqlOf({
      modules: { "custom-fields": { options: { layout: "inline" } } },
    });

    expect(inline).not.toContain("archive_field_definition");
    expect(inline).toContain("purge_field_definition");

    const modules = {
      "custom-fields": {
        tables: {
          definitions: "app.field_definitions",
          options: "app.field_options",
          values: "app.field_values",
        },
        columns: { definitions: { archivedAt: null } },
      },
    };

    const own = sqlOf({ modules, ownTables: ownTablesOf(modules) });

    expect(own).not.toContain("archive_field_definition");
    expect(own).not.toContain("include_archived boolean");
    expect(own).toContain("purge_field_definition");
  });

  it("audits protected reads once per call with auditReads", () => {
    const sql = sqlOf(
      { modules: { "custom-fields": { options: { auditReads: true } } } },
      ["field-encryption", "audit"],
    );

    expect(sql).toContain("event_type => 'field_value.viewed'");
    expect(sql).toContain("category => 'read'");
    expect(sql).toContain(
      `jsonb_agg(v."id") filter (where coalesce(d."encrypted", false) or coalesce(d."sensitive", false))`,
    );
  });

  it("audits every read in the inline layout", () => {
    const sql = sqlOf(
      {
        modules: {
          "custom-fields": { options: { layout: "inline", auditReads: true } },
        },
      },
      ["audit"],
    );

    expect(sql).toContain(`jsonb_agg(v."id") filter (where true)`);
    expect(sql).not.toContain("encrypt_field_definition");
  });

  it("reads values of a record-checked type through the record", () => {
    const sql = sqlOf(
      {
        subjects: {
          drive_node: driveSubject(),
          task: {
            table: "public.tasks",
            idType: "bigint",
            permissions: { read: "tasks.read" },
          },
        },
      },
      ["subjects", "drive"],
    );

    expect(sql).toContain(
      `case when get_field_values.subject_type in ('drive_node') then case get_field_values.subject_type`,
    );
    expect(sql).toContain(
      `coalesce("better_supabase"."drive_node_readable"(s."id"), false)`,
    );
    expect(sql).toContain(
      `else coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false) end`,
    );
    expect(sql).toContain(
      `coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'fields'), false)`,
    );
  });

  it("reads every type through the record with the readAccess option", () => {
    const sql = sqlOf(
      {
        subjects: {
          task: {
            table: "public.tasks",
            idType: "bigint",
            permissions: { read: "tasks.read" },
          },
        },
        modules: { "custom-fields": { options: { readAccess: "record" } } },
      },
      ["subjects"],
    );

    expect(sql).not.toContain("get_field_values.tenant, 'custom_fields.read'");
    expect(sql).toContain(
      `when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (get_field_values.subject_id)::bigint`,
    );
  });

  it("keeps the tenant read key for a record type without a read permission", () => {
    const sql = sqlOf(
      {
        subjects: {
          task: {
            table: "public.tasks",
            idType: "bigint",
            permissions: { read: "tasks.read" },
          },
          note: { table: "public.notes" },
        },
        modules: { "custom-fields": { options: { readAccess: "record" } } },
      },
      ["subjects"],
    );

    expect(sql).not.toContain(`when 'note' then exists`);
    expect(sql).toContain(
      `when get_field_values.subject_type in ('task') then case get_field_values.subject_type`,
    );
    expect(sql).toContain(
      `else coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false) end`,
    );
  });

  it("keeps the tenant read key without record-checked types", () => {
    expect(sqlOf()).toContain(
      `and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false))`,
    );
  });

  it("needs record types for the readAccess option", () => {
    expect(() =>
      sqlOf({
        modules: { "custom-fields": { options: { readAccess: "record" } } },
      }),
    ).toThrow(/readAccess "record" needs record types/u);
  });

  it("needs the audit block for auditReads", () => {
    expect(() =>
      sqlOf({
        modules: { "custom-fields": { options: { auditReads: true } } },
      }),
    ).toThrow("auditReads needs the audit block");
  });

  describe("registered entities, packs and per-entity values", () => {
    const registry = {
      subjects: {
        task: {
          table: "public.tasks",
          idType: "bigint",
          permissions: { read: "tasks.read" },
        },
      },
    } as const;

    it("rejects an entity that is not a registered subject type", () => {
      const sql = sqlOf(registry, ["subjects"]);

      expect(sql).toContain(
        `if upsert_field_definition.entity is null or upsert_field_definition.entity <> all (array['task']::text[]) then`,
      );
      expect(sql).toContain("CUSTOM_FIELD_ENTITY_UNKNOWN");
    });

    it("leaves the entity free text without registered types", () => {
      expect(sqlOf()).not.toContain("CUSTOM_FIELD_ENTITY_UNKNOWN");
    });

    it("installs a field pack idempotently by pack and key", () => {
      const sql = sqlOf(registry, ["subjects"]);

      expect(sql).toContain(
        'create or replace function "better_supabase"."install_field_pack"(tenant uuid, pack jsonb)',
      );
      expect(sql).toContain("CUSTOM_FIELD_PACK_INVALID");
      expect(sql).toContain("CUSTOM_FIELD_PACK_CONFLICT");
      expect(sql).toContain(`"pack" text,`);
      expect(sql).toContain(`"pack_version" integer,`);
    });

    it("has no pack function in the inline layout", () => {
      const sql = sqlOf({
        modules: { "custom-fields": { options: { layout: "inline" } } },
      });

      expect(sql).not.toContain("install_field_pack");
    });

    it("writes values by external key through an imports target", () => {
      const sql = sqlOf(registry, ["subjects", "imports"]);

      expect(sql).toContain("import_field_value");
      expect(sql).toContain("CUSTOM_FIELD_VALUE_INVALID");
    });

    it("keeps values per legal entity with the legal-entities block", () => {
      const sql = sqlOf({}, [
        "memberships",
        "permissions",
        "settings",
        "legal-entities",
      ]);

      expect(sql).toContain(
        `get_field_values"(tenant uuid, subject_type text, subject_id text, legal_entity uuid default null)`,
      );
      expect(sql).toContain("x.legal_entity_id nulls last");
      expect(sql).toContain("legal_entity uuid default null)");
    });
  });

  it("scopes definitions to a parent record and holds values to it", () => {
    const sql = sqlOf({
      modules: {
        "custom-fields": {
          options: { scopes: { deal: { pipeline: "pipeline_id" } } },
        },
      },
      subjects: { deal: { table: "app.deals", idType: "uuid" } },
    });

    expect(sql).toContain(`"scope_type" text,`);
    expect(sql).toContain(
      `"scope_field_definition"(definition uuid, scope_type text, scope_id text)`,
    );
    expect(sql).toContain(`"list_subject_field_definitions"`);
    expect(sql).toContain(`s."pipeline_id"::text = d."scope_id"`);
    expect(sql).toContain(`CUSTOM_FIELD_SCOPE_MISMATCH`);
    expect(sql).toContain(`'scopeType', d."scope_type"`);
  });

  it("refuses scopes on a layout without definitions or for an unknown record type", () => {
    expect(() =>
      sqlOf({
        modules: {
          "custom-fields": {
            options: {
              layout: "inline",
              scopes: { deal: { pipeline: "pipeline_id" } },
            },
          },
        },
      }),
    ).toThrow(/scopes applies only to layout "normalized"/);

    expect(() =>
      sqlOf({
        modules: {
          "custom-fields": {
            options: { scopes: { nothing: { pipeline: "pipeline_id" } } },
          },
        },
      }),
    ).toThrow(/not a record type of this block/);
  });

  it("reads field values for lists through definer helpers that skip sensitive fields", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `"field_filter_subjects"(tenant uuid, subject_type text, fields jsonb)`,
    );
    expect(sql).toContain(
      `"field_sort_definition"(tenant uuid, subject_type text, key text)`,
    );
    expect(sql).toContain(
      `"field_sort_value"(tenant uuid, subject_type text, subject_id text, definition uuid)`,
    );
    expect(sql).toContain(`not d."sensitive"`);
  });

  describe("get_field_values_for_subjects", () => {
    const batchOf = (sql: string): string => {
      const start = sql.indexOf(
        `create or replace function "better_supabase"."get_field_values_for_subjects"`,
      );

      return sql.slice(start, sql.indexOf("$$;", start));
    };

    it("renders a set-based normalized batch read with definition metadata and no protected fields", () => {
      const sql = sqlOf(
        { modules: { "custom-fields": { options: { auditReads: true } } } },
        ["field-encryption", "audit"],
      );

      const batch = batchOf(sql);

      expect(batch).toContain(
        `"get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[])`,
      );
      expect(batch).toMatch(/returns jsonb\s+language plpgsql\s+stable/u);
      expect(batch).toContain("'definitionId', d.\"id\"");
      expect(batch).toContain("'rank', d.\"rank\"");
      expect(batch).toContain(
        `and d."tenant_id" = get_field_values_for_subjects.tenant`,
      );
      expect(batch).toContain(
        `and d."entity" = get_field_values_for_subjects.subject_type`,
      );
      expect(batch).toContain(`not coalesce(d."sensitive", false)`);
      expect(batch).toContain(`not coalesce(d."encrypted", false)`);
      expect(batch).not.toContain("field_open");
      expect(batch).not.toContain("field_key");
      expect(batch).not.toContain("audit_event");
      expect(batch).not.toContain(`"get_field_values"(`);
      expect(batch).toContain("CUSTOM_FIELD_INVALID");
    });

    it("adds legal_entity resolution per record and definition with legal-entities", () => {
      const sql = sqlOf({}, [
        "memberships",
        "permissions",
        "settings",
        "legal-entities",
      ]);

      const batch = batchOf(sql);

      const rerunnable = sqlOf({ rerunnable: true }, [
        "memberships",
        "permissions",
        "settings",
        "legal-entities",
      ]);

      expect(rerunnable).toContain(
        `drop function if exists "better_supabase"."get_field_values_for_subjects"(uuid, text, text[]);`,
      );
      expect(batch).toContain(
        `"get_field_values_for_subjects"(tenant uuid, subject_type text, subject_ids text[], legal_entity uuid default null)`,
      );
      expect(batch).toContain(
        `select distinct on (x."subject_id", x."definition_id") x.*`,
      );
      expect(batch).toContain(
        `order by x."subject_id", x."definition_id", x.legal_entity_id nulls last`,
      );
    });

    it("uses record read gates and scopes in the batch read", () => {
      const sql = sqlOf(
        {
          subjects: {
            drive_node: driveSubject(),
            deal: {
              table: "app.deals",
              idType: "uuid",
              permissions: { read: "deals.read" },
            },
          },
          modules: {
            "custom-fields": {
              options: {
                readAccess: "record",
                scopes: { deal: { pipeline: "pipeline_id" } },
              },
            },
          },
        },
        ["subjects", "drive"],
      );

      const batch = batchOf(sql);

      expect(batch).toContain(`when 'drive_node' then`);
      expect(batch).toContain(
        `coalesce("better_supabase"."drive_node_readable"(s."id"), false)`,
      );
      expect(batch).toContain(`s."pipeline_id"::text = d."scope_id"`);
      expect(batch).toContain(`(req.id)::uuid`);
    });

    it("keeps inline rows as id and text and audits inline reads when auditReads is on", () => {
      const plain = batchOf(
        sqlOf({
          modules: { "custom-fields": { options: { layout: "inline" } } },
        }),
      );

      expect(plain).toMatch(/returns jsonb\s+language plpgsql\s+stable/u);
      expect(plain).toContain(
        `jsonb_build_object('id', v."id", 'text', v."value_text")`,
      );
      expect(plain).not.toContain("'definitionId'");
      expect(plain).not.toContain("audit_event");

      const audited = batchOf(
        sqlOf(
          {
            modules: {
              "custom-fields": {
                options: { layout: "inline", auditReads: true },
              },
            },
          },
          ["audit"],
        ),
      );

      expect(audited).toMatch(/returns jsonb\s+language plpgsql\s+volatile/u);
      expect(audited).toContain("event_type => 'field_value.viewed'");
      expect(audited).toContain("category => 'read'");
    });
  });
});
