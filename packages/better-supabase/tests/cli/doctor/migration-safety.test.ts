import { describe, expect, it } from "vitest";

import type { DoctorContext, TextFile } from "../../../src/cli/doctor/rules.ts";

import {
  MIGRATION_SAFETY_RULES,
  migrationVersion,
  unappliedMigrations,
} from "../../../src/cli/doctor/migration-safety.ts";
import { RULE_CODES } from "../../../src/cli/doctor/rules.ts";
import {
  addNotNullCheck,
  notNullCheckName,
  validateConstraint,
} from "../../../src/sql/shared.ts";
import { primeFiles } from "../../helpers/prime-statements.ts";

const migration = (version: string, text: string): TextFile => ({
  path: `supabase/migrations/${version}_change.sql`,
  text,
});

const context = (
  files: readonly TextFile[],
  extra: Partial<{ since: string; applied: readonly string[] }> = {},
): DoctorContext =>
  // SAFETY: the rules read only these fields of the context.
  ({
    config: {
      doctor:
        extra.since === undefined
          ? {}
          : { migrationSafety: { since: extra.since } },
    },
    configToml: undefined,
    sqlFiles: files,
    ...(extra.applied === undefined
      ? {}
      : {
          database: {
            describe: "test",
            session: true,
            query: async () =>
              extra.applied?.map((version) => ({ version })) ?? [],
          },
        }),
  }) as unknown as DoctorContext;

const run = async (
  code: string,
  files: readonly TextFile[],
  extra?: Parameters<typeof context>[1],
): Promise<string[]> => {
  const rule = MIGRATION_SAFETY_RULES.find((each) => each.code === code);

  await primeFiles(files);

  return (await rule!.check(context(files, extra))).map(
    (finding) => finding.message,
  );
};

describe("migration safety", () => {
  it("registers BS229 to BS235", () => {
    for (const code of [
      "BS229",
      "BS230",
      "BS231",
      "BS232",
      "BS233",
      "BS234",
      "BS235",
    ]) {
      expect(RULE_CODES).toContain(code);
    }
  });

  it("BS229 flags an index without concurrently on a table the file didn't create", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "create table tasks (id uuid primary key, title text);",
          "create index tasks_title_idx on tasks (title);",
          "create index projects_name_idx on public.projects (name);",
          "create index concurrently projects_slug_idx on projects (slug);",
        ].join("\n"),
      ),
    ];

    expect(await run("BS229", files)).toEqual([
      expect.stringContaining(":3: creates an index on public.projects"),
    ]);
  });

  it("BS229 asks for concurrently in a transaction the CLI opens, and for a move out of one the file opens", async () => {
    const index =
      "create index rules_dimension_idx on better_supabase.rules (dimension_id);";

    const files = [
      // A migration pg-delta wrote: the Supabase CLI runs a concurrent build
      // in it on its own, so `concurrently` is the fix there too.
      migration(
        "20260101000000",
        [
          "SET local check_function_bodies = off;",
          "set lock_timeout = '5s';",
          "alter table better_supabase.rules add column dimension_id uuid;",
          index,
        ].join("\n"),
      ),
      migration(
        "20260102000000",
        ["begin;", index, "commit;", index, "rollback to savepoint s;"].join(
          "\n",
        ),
      ),
      migration(
        "20260103000000",
        [
          "set lock_timeout = '5s';",
          "create index concurrently rules_tenant_idx on better_supabase.rules (tenant_id);",
        ].join("\n"),
      ),
    ];

    expect(await run("BS229", files, { since: "0" })).toEqual([
      expect.stringMatching(
        /_change\.sql:4: .* Write `create index concurrently`: the Supabase CLI runs it on its own/u,
      ),
      expect.stringMatching(
        /:2: .* inside the file's begin and commit, .* Move the statement after the commit/u,
      ),
      expect.stringMatching(/:4: .* Write `create index concurrently`/u),
    ]);
  });

  it("BS240 flags a renamed or removed enum value", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter type public.status rename value 'draft' to 'new';",
          "delete from pg_enum where enumlabel = 'old';",
          "alter type public.status add value 'paused';",
          "alter type public.status rename to state;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS240", files)).toEqual([
      expect.stringContaining(":1: renames or removes an enum value"),
      expect.stringContaining(":2: renames or removes an enum value"),
    ]);
  });

  it("BS230 flags a foreign key or check without not valid", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter table tasks add constraint tasks_project_fkey foreign key (project_id) references projects (id);",
          "alter table tasks add constraint tasks_points check (points > 0) not valid;",
          "alter table tasks validate constraint tasks_points;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS230", files)).toEqual([
      expect.stringContaining("adds a foreign key to public.tasks"),
    ]);
  });

  it("BS231 flags type changes and set not null without a validated check", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter table tasks alter column points type bigint;",
          "alter table tasks alter column title set not null;",
          "alter table notes add constraint body_set check (body is not null) not valid;",
          "alter table notes validate constraint body_set;",
          "alter table notes alter column body set not null;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS231", files)).toEqual([
      expect.stringContaining("changes a column type of public.tasks"),
      expect.stringContaining("sets not null on a column of public.tasks"),
    ]);
  });

  it("BS232 flags a volatile default on an existing table", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter table tasks add column token uuid default gen_random_uuid();",
          "alter table tasks add column created_at timestamptz default now();",
        ].join("\n"),
      ),
    ];

    expect(await run("BS232", files)).toEqual([
      expect.stringContaining("volatile default (gen_random_uuid())"),
    ]);
  });

  it("BS233 asks for lock_timeout before the first exclusive lock", async () => {
    expect(
      await run("BS233", [
        migration("20260101000000", "alter table tasks add column due date;"),
      ]),
    ).toEqual([expect.stringContaining("without setting lock_timeout")]);

    expect(
      await run("BS233", [
        migration(
          "20260101000000",
          "set lock_timeout = '5s';\nalter table tasks add column due date;",
        ),
      ]),
    ).toEqual([]);

    expect(
      await run("BS233", [
        migration(
          "20260101000000",
          "create table t (id int);\nalter table t enable row level security;",
        ),
      ]),
    ).toEqual([]);
  });

  it("BS234 reports drops and renames as info", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "drop table old_things;",
          "alter table tasks drop column notes;",
          "alter table tasks rename column title to name;",
          "alter table tasks alter column due drop default;",
          "alter table tasks rename constraint a to b;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS234", files)).toEqual([
      expect.stringContaining("drops a table"),
      expect.stringContaining("drops a column of public.tasks"),
      expect.stringContaining("renames public.tasks"),
    ]);
  });

  it("BS235 flags a better_supabase function dropped without the same signature", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "drop function if exists better_supabase.audit(regclass, text[], text[], text, text, text, text, text, text);",
          "create or replace function better_supabase.audit(target regclass, ignore text[] default '{}', redact text[] default '{}', key_columns text[] default null, category text default null, event_prefix text default null, target_type text default null, tenant_column text default null, label_column text default null, tenant_path text default null, tenant_function text default null) returns void language sql as $$ select 1 $$;",
          'drop function "better_supabase"."purge"(interval);',
          "drop function better_supabase.set_actor();",
          "create function better_supabase.set_actor() returns trigger language plpgsql as $$ begin return new; end $$;",
          "drop function public.mine(numeric(10, 2), out total int);",
          "drop function better_supabase.pick(numeric(10, 2), out total int);",
          "create function better_supabase.pick(value numeric(10, 2), out total int, out rest int) language sql as $$ select 1, 2 $$;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS235", files)).toEqual([
      expect.stringContaining(":1: drops better_supabase.audit"),
      expect.stringContaining(":3: drops better_supabase.purge"),
    ]);
  });

  it("BS230 flags a foreign key or check written inline in add column", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter table invoices add column project_id uuid references projects (id);",
          "alter table invoices add column if not exists points int check (points > 0);",
          "alter table invoices add column note text, add constraint invoices_note check (note <> '') not valid;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS230", files)).toEqual([
      expect.stringContaining(
        ":1: adds column project_id to public.invoices with an inline foreign key",
      ),
      expect.stringContaining(
        ":2: adds column points to public.invoices with an inline check",
      ),
    ]);
  });

  it("BS231 flags a not null column without a default", async () => {
    const files = [
      migration(
        "20260101000000",
        [
          "alter table invoices add column currency text not null;",
          "alter table invoices add column status text not null default 'open';",
          "alter table invoices add column id2 bigint not null generated always as identity;",
        ].join("\n"),
      ),
    ];

    expect(await run("BS231", files)).toEqual([
      expect.stringContaining(
        ":1: adds column currency to public.invoices as not null without a default",
      ),
    ]);
  });

  it("passes every step of expand and contract", async () => {
    const steps = [
      migration(
        "20260101000000",
        [
          "set lock_timeout = '5s';",
          "alter table invoices add column organization_id uuid;",
          addNotNullCheck({
            table: "public.invoices",
            column: "organization_id",
          }),
          "alter table invoices add constraint invoices_organization_id_fkey foreign key (organization_id) references organizations (id) not valid;",
        ].join("\n"),
      ),
      migration(
        "20260201000000",
        [
          validateConstraint(
            "public.invoices",
            notNullCheckName("invoices", "organization_id"),
          ),
          "alter table invoices validate constraint invoices_organization_id_fkey;",
        ].join("\n"),
      ),
      migration(
        "20260301000000",
        [
          "set lock_timeout = '5s';",
          validateConstraint(
            "public.invoices",
            notNullCheckName("invoices", "organization_id"),
          ),
          "alter table invoices alter column organization_id set not null;",
        ].join("\n"),
      ),
    ];

    for (const step of steps) {
      for (const code of ["BS229", "BS230", "BS231", "BS232", "BS233"]) {
        expect(await run(code, [step])).toEqual([]);
      }
    }
  });

  it("BS233 doesn't count a statement that only validates constraints", async () => {
    expect(
      await run("BS233", [
        migration(
          "20260101000000",
          'alter table public.invoices validate constraint "invoices_currency_not_null";',
        ),
      ]),
    ).toEqual([]);

    expect(
      await run("BS233", [
        migration(
          "20260101000000",
          "alter table invoices validate constraint a, alter column b set not null;",
        ),
      ]),
    ).toEqual([expect.stringContaining("without setting lock_timeout")]);
  });

  it("checks only the newest migration offline without since", async () => {
    const files = [
      migration("20260101000000", "alter table a add column x int;"),
      migration("20260201000000", "alter table b add column y int;"),
    ];

    expect(
      (await unappliedMigrations(context(files))).map((file) => file.path),
    ).toEqual(["supabase/migrations/20260201000000_change.sql"]);
  });

  it("checks the migrations after since, or the ones the database hasn't applied", async () => {
    const files = [
      migration("20260101000000", ""),
      migration("20260201000000", ""),
      migration("20260301000000", ""),
    ];

    expect(
      (
        await unappliedMigrations(
          context(files, { since: "20260101000000_change.sql" }),
        )
      ).map((file) => migrationVersion(file.path)),
    ).toEqual(["20260201000000", "20260301000000"]);

    expect(
      (
        await unappliedMigrations(
          context(files, { applied: ["20260101000000", "20260301000000"] }),
        )
      ).map((file) => migrationVersion(file.path)),
    ).toEqual(["20260201000000"]);
  });
});
