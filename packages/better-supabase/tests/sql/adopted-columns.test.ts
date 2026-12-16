import { describe, expect, it } from "vitest";

import {
  adoptedColumnProblems,
  adoptedTables,
  primeAdoption,
} from "../../src/cli/adopted-columns.ts";
import { ownTablesOf } from "../fixtures/own-tables.ts";
import { adoptedTablesOf } from "../helpers/facts.ts";

describe("adoptedColumnProblems", () => {
  it("leaves the columns the app's organizations table lacks to the block, which adds them", async () => {
    const files = [
      {
        text: `create table public.organizations (
  id uuid primary key,
  name text not null,
  slug text
);`,
      },
    ];

    expect(
      await adoptedColumnProblems(
        {
          organizations: { tables: { organizations: "public.organizations" } },
        },
        files,
        ["public"],
        { "public.organizations": "supabase/schemas/organizations.sql" },
      ),
    ).toEqual([]);
    expect(
      await adoptedColumnProblems(
        {
          organizations: {
            tables: { organizations: "public.organizations" },
            columns: {
              organizations: {
                slug: null,
                createdBy: null,
                createdAt: null,
                updatedAt: null,
                deletedAt: null,
                disabledAt: null,
              },
            },
          },
        },
        files,
        ["public"],
        { "public.organizations": "supabase/schemas/organizations.sql" },
      ),
    ).toEqual([]);
  });

  it("finds nothing without the app's tables", async () => {
    expect(
      await adoptedTablesOf({
        organizations: { tables: { organizations: "public.organizations" } },
      }),
    ).toEqual([]);
  });

  it("skips the columns a module maps to null or does not read under its options", async () => {
    const events = (
      await adoptedTablesOf(
        {
          outbox: {
            tables: { events: "public.app_events" },
            columns: {
              events: {
                position: "id",
                source: null,
                subject: null,
                tenant: null,
                key: null,
                actor: null,
              },
            },
          },
        },
        { "public.app_events": "supabase/schemas/events.sql" },
      )
    ).find((table) => table.logical === "events");

    expect(events?.columns).toEqual({
      id: "id",
      position: "id",
      type: "type",
      payload: "payload",
      createdAt: "created_at",
      // The outbox records W3C Trace Context on each event by default.
      traceparent: "traceparent",
      tracestate: "tracestate",
      // And what caused the event, with the version of its data.
      causation: "causation_id",
      correlation: "correlation_id",
      schemaVersion: "schema_version",
    });

    const secrets = async (secretStorage: string) =>
      Object.keys(
        (
          await adoptedTablesOf(
            {
              webhooks: {
                tables: { secrets: "public.hook_secrets" },
                options: { secretStorage },
              },
            },
            { "public.hook_secrets": "supabase/schemas/hooks.sql" },
          )
        ).find((table) => table.logical === "secrets")?.columns ?? {},
      );

    expect(await secrets("vault")).toContain("vaultId");
    expect(await secrets("vault")).not.toContain("secret");
    expect(await secrets("column")).toContain("secret");
    expect(await secrets("column")).not.toContain("vaultId");
  });

  it("passes an enum locale on the app's profiles table, which the module casts", async () => {
    const files = [
      {
        text: `create type public.app_locale as enum ('en', 'nl', 'de');
create table public.profiles (
  id uuid primary key,
  email text,
  username text,
  locale public.app_locale not null default 'en',
  created_at timestamptz not null,
  updated_at timestamptz not null
);`,
      },
    ];

    expect(
      await adoptedColumnProblems(
        {
          profiles: {
            tables: { profiles: "public.profiles" },
            columns: { profiles: { locale: "locale" } },
          },
        },
        files,
        ["public"],
        { "public.profiles": "supabase/schemas/profiles.sql" },
      ),
    ).toEqual([]);
  });

  it("passes a domain locale on the app's profiles table, which the module casts", async () => {
    const files = [
      {
        text: `create type public.app_locale as enum ('en', 'nl', 'de');
create domain public.locale_tag as public.app_locale;
create table public.profiles (
  id uuid primary key,
  email text,
  username text,
  locale public.locale_tag,
  created_at timestamptz not null,
  updated_at timestamptz not null
);`,
      },
    ];

    expect(
      await adoptedColumnProblems(
        {
          profiles: {
            tables: { profiles: "public.profiles" },
            columns: { profiles: { locale: "locale" } },
          },
        },
        files,
        ["public"],
        { "public.profiles": "supabase/schemas/profiles.sql" },
      ),
    ).toEqual([]);
  });

  it("refuses an enum column the module writes as text, and passes one it casts", async () => {
    const files = [
      {
        text: `create type public.tag_kind as enum ('task', 'customer');
create table public.org_tags (
  id uuid primary key,
  organization_id uuid not null,
  kind public.tag_kind not null,
  name text not null,
  slug text not null,
  color text,
  description text,
  created_at timestamptz not null,
  updated_at timestamptz not null
);
create table public.app_events (
  id uuid primary key,
  position bigint not null,
  type public.tag_kind not null,
  source text,
  subject text,
  organization_id uuid,
  key text,
  payload jsonb not null,
  actor_id uuid,
  created_at timestamptz not null,
  xid xid8 not null
);`,
      },
    ];

    const tags = {
      tags: {
        tables: { tags: "public.org_tags", taggings: null },
        columns: { tags: { tenant: "organization_id", rank: null } },
      },
    };

    expect(
      await adoptedColumnProblems(tags, files, ["public"], {
        "public.org_tags": "supabase/schemas/tags.sql",
      }),
    ).toEqual([]);

    expect(
      await adoptedColumnProblems(
        { outbox: { tables: { events: "public.app_events" } } },
        files,
        ["public"],
        { "public.app_events": "supabase/schemas/events.sql" },
      ),
    ).toEqual([
      "blocks.outbox writes text into public.app_events.type (events.type), which is the enum public.tag_kind. Postgres does not cast text to an enum, so the module's functions fail. Change the column to text with a check constraint on its values.",
    ]);

    expect(
      await adoptedColumnProblems(
        { tags: { tables: { tags: "public.org_tags" } } },
        files,
        ["public"],
        { "public.org_tags": "supabase/schemas/tags.sql" },
      ),
    ).toEqual([]);
  });

  it("names the tenant column from sql.tenantColumn without a columns entry", async () => {
    const [table] = await adoptedTablesOf(
      { tags: { tables: { tags: "public.org_tags" } } },
      { "public.org_tags": "supabase/schemas/tags.sql" },
      { blockTenantColumn: "organization_id" },
    );

    expect(table?.columns["tenant"]).toBe("organization_id");
  });

  it("lists the text columns each app table takes without a cast", async () => {
    const [table] = await adoptedTablesOf(
      { numbering: { tables: { sequences: "public.org_sequences" } } },
      { "public.org_sequences": "supabase/schemas/sequences.sql" },
    );

    expect(table?.textColumns).toEqual(["scope", "period"]);
  });

  it("leaves out a mappable column the app gives a values entry", async () => {
    const employees = async (
      values?: Record<string, Record<string, Record<string, string>>>,
    ) =>
      (
        await adoptedTablesOf(
          {
            memberships: {},
            employees: {
              tables: { employees: "public.staff" },
              ...(values ? { values } : {}),
            },
          },
          { "public.staff": "supabase/schemas/staff.sql" },
        )
      ).find((table) => table.logical === "employees")?.textColumns;

    expect(await employees()).toContain("employmentType");
    expect(
      await employees({ employees: { employmentType: {} } }),
    ).not.toContain("employmentType");
    expect(
      await employees({ employees: { employmentType: { intern: "trainee" } } }),
    ).not.toContain("employmentType");
  });

  it("reads the writes the module's options add", async () => {
    const tables = { history: "public.status_history" };

    const machines = {
      quote: {
        table: "public.quotes",
        column: "status",
        initial: "draft",
        transitions: { draft: ["sent"] },
      },
    };

    const history = async (options?: Record<string, unknown>) =>
      (
        await adoptedTablesOf(
          { "state-machine": { tables, ...(options ? { options } : {}) } },
          { "public.status_history": "supabase/schemas/history.sql" },
        )
      ).find((table) => table.logical === "history")?.textColumns;

    expect(await history()).toEqual([]);
    expect(await history({ machines })).toEqual([
      "subjectId",
      "actorName",
      "actorEmail",
      "userAgent",
      "reason",
    ]);
  });

  it("skips a tasks table the install leaves out", async () => {
    const modules = { tasks: { tables: { items: "public.work_items" } } };
    const own = ownTablesOf(modules);

    await primeAdoption(modules, own);

    const tables = adoptedTables(modules, own);

    expect(tables.map((table) => table.logical)).toContain("items");
  });
});
