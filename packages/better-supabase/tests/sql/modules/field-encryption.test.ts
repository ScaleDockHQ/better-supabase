import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const BLOCKS = [
  "memberships",
  "permissions",
  "field-encryption",
  "custom-fields",
];

function schemaOf(layout: BlockSqlLayout = {}): string {
  return renderBlocks(BLOCKS, layout)
    .filter((file) => file.module === "field-encryption")
    .map((file) => file.contents)
    .join("\n");
}

const rotation = (sql: string): string =>
  sql.slice(sql.indexOf("rotate_field_key"));

describe("field-encryption module", () => {
  it("re-encrypts the custom field values custom-fields contributes", () => {
    const sql = rotation(schemaOf());

    expect(sql).toContain(
      `lock table "better_supabase"."field_values" in exclusive mode;`,
    );
    expect(sql).toContain(
      `where 'tenant:' || (x."tenant_id")::text = rotate_field_key.owner`,
    );
    expect(sql).toContain("perform vault.update_secret(v_secret, v_new);");
  });

  it("re-encrypts app table columns and the sealed columns the options list", () => {
    const sql = schemaOf({
      appTables: {
        charts: { columns: { diagnosis: { type: "text", encrypted: true } } },
        diaries: {
          scope: "user",
          columns: { entry: { type: "text", encrypted: true } },
        },
      },
      modules: {
        "field-encryption": {
          options: {
            sealed: [
              {
                table: "public.legacy_notes",
                columns: ["body"],
                owner: "tenant",
                column: "org_id",
              },
            ],
          },
        },
      },
    });

    expect(rotation(sql)).toContain(
      `lock table "public"."charts", "public"."diaries", "public"."legacy_notes", "better_supabase"."field_values" in exclusive mode;`,
    );
    expect(sql).toContain(
      `where 'user:' || (x."user_id")::text = rotate_field_key.owner and (left(x."entry", 5) = 'bsf1:')`,
    );
    expect(sql).toContain(
      `where 'tenant:' || (x."org_id")::text = rotate_field_key.owner and (left(x."body", 5) = 'bsf1:')`,
    );
    expect(sql).toContain(
      `'[{"table":"charts","column":"diagnosis"},{"table":"legacy_notes","column":"body"}]'::jsonb`,
    );
    expect(sql).toContain(`'[{"table":"diaries","column":"entry"}]'::jsonb`);
  });

  it("lets a member rotate only with field_encryption.manage, and reads no key material", () => {
    const sql = schemaOf();

    expect(sql).toContain("'field_encryption.manage'");
    expect(sql).toContain(
      `grant execute on function "better_supabase"."rotate_field_key"(text) to authenticated, service_role;`,
    );
    expect(
      sql.slice(sql.indexOf("field_key_status"), sql.indexOf("drop_field_key")),
    ).not.toContain("decrypted_secret");
  });

  it("writes a seal trigger for a sealed entry with trigger: true, and none without", () => {
    const sealed = (trigger?: boolean) =>
      schemaOf({
        modules: {
          "field-encryption": {
            options: {
              sealed: [
                {
                  table: "vault_it.secrets",
                  columns: ["token", "password"],
                  owner: "tenant",
                  column: "org_id",
                  ...(trigger === undefined ? {} : { trigger }),
                },
              ],
            },
          },
        },
      });

    const sql = sealed(true);

    expect(sql).toContain(
      `create or replace function "better_supabase"."vault_it__secrets_seal"()`,
    );
    expect(sql).toContain(
      `before insert or update of "org_id", "token", "password" on "vault_it"."secrets"`,
    );
    expect(sql).toContain(`v_owner text := 'tenant:' || (new."org_id")::text;`);
    expect(sql).toContain(
      `new."token" := "better_supabase"."field_seal"(v_key, new."token");`,
    );
    expect(sql).toContain(
      `new."password" := "better_supabase"."field_seal"(v_key, "better_supabase"."field_open"("better_supabase"."field_key"(v_old_owner, false), new."password"));`,
    );
    expect(sealed()).not.toContain("vault_it__secrets_seal");
    expect(sealed(false)).toBe(sealed());
  });

  it("writes a service-role reveal for a sealed entry with reveal, and a guarded one with guard", () => {
    const sealed = (reveal?: unknown, owner = "tenant") =>
      schemaOf({
        modules: {
          "field-encryption": {
            options: {
              sealed: [
                {
                  table: "public.connection_secrets",
                  columns: ["token"],
                  owner,
                  ...(reveal === undefined ? {} : { reveal }),
                },
              ],
            },
          },
        },
      });

    const plain = sealed(true);

    expect(plain).toContain(
      `create or replace function "better_supabase"."connection_secrets_reveal"(owner uuid, keys uuid[])`,
    );
    expect(plain).toContain(`returns table ("id" uuid, "token" text)`);
    expect(plain).toContain(`if not v_service then`);
    expect(plain).toContain(
      `grant execute on function "better_supabase"."connection_secrets_reveal"(uuid, uuid[]) to service_role;`,
    );
    expect(plain).toContain(
      `grant execute on function "public"."connection_secrets_reveal"(uuid, uuid[]) to service_role;`,
    );
    expect(plain).not.toContain("create policy");

    const guarded = sealed({
      by: "connection_id",
      guard: "public.connection_secret_reveal_allowed",
    });

    expect(guarded).toContain(
      `(v_service or coalesce(public.connection_secret_reveal_allowed(connection_secrets_reveal.owner, t."connection_id"), false))`,
    );
    expect(guarded).toContain(
      `grant execute on function "public"."connection_secrets_reveal"(uuid, uuid[]) to authenticated, service_role;`,
    );
    expect(sealed(true, "app")).toContain(
      `"public"."connection_secrets_reveal"(keys uuid[])`,
    );
    expect(sealed()).not.toContain("connection_secrets_reveal");
    expect(sealed(false)).toBe(sealed());
  });

  it("refuses a reveal with an unknown key type or a guard that is not schema.function", () => {
    const render = (reveal: unknown) => () =>
      schemaOf({
        modules: {
          "field-encryption": {
            options: {
              sealed: [
                {
                  table: "public.notes",
                  columns: ["a"],
                  owner: "tenant",
                  reveal,
                },
              ],
            },
          },
        },
      });

    expect(render({ type: "jsonb" })).toThrow(
      /reveal\.type must be uuid, text, bigint, integer/u,
    );
    expect(render({ guard: "allowed" })).toThrow(
      /reveal\.guard must be a "schema\.function" name/u,
    );
    expect(render("yes")).toThrow(/reveal must be true or/u);
  });

  it("refuses a sealed entry that names no schema, columns or owner", () => {
    const render = (sealed: unknown) => () =>
      schemaOf({ modules: { "field-encryption": { options: { sealed } } } });

    expect(
      render([{ table: "notes", columns: ["a"], owner: "tenant" }]),
    ).toThrow(/sealed\[0\]\.table must be schema\.table/u);
    expect(
      render([{ table: "public.notes", columns: [], owner: "tenant" }]),
    ).toThrow(/columns must list at least one column/u);
    expect(
      render([
        { table: "public.notes", columns: ["a"], owner: "app", trigger: "yes" },
      ]),
    ).toThrow(/sealed\[0\]\.trigger must be true or false/u);
    expect(
      render([{ table: "public.notes", columns: ["a"], owner: "team" }]),
    ).toThrow(/owner must be tenant, user or app/u);
    expect(
      render([{ table: "public.notes", columns: ["A b"], owner: "app" }]),
    ).toThrow(/columns\[0\] must be a lowercase SQL name/u);
  });
});
