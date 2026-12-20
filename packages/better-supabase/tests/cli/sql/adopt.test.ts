import { describe, expect, it } from "vitest";

import type { CatalogTable } from "../../../src/cli/introspect/types.ts";
import type { ExistingTable } from "../../../src/cli/sql/adopt.ts";

import {
  adoptableBlocks,
  describeProposal,
  existingTables,
  hasDefaultTable,
  proposeAdoption,
  qualifiedName,
} from "../../../src/cli/sql/adopt.ts";
import { SQL_MODULES } from "../../../src/sql/index.ts";

const table = (
  name: string,
  columns: Record<string, string>,
): ExistingTable => {
  const [schema, bare] = qualifiedName(name).split(".");

  return {
    schema: schema!,
    name: bare!,
    columns: Object.entries(columns).map(([column, udt]) => ({
      name: column,
      udt,
    })),
  };
};

/** Every table of `block` under its default name, with its default columns. */
const defaults = (block: string): ExistingTable[] =>
  Object.values(SQL_MODULES[block]?.names?.tables ?? {}).map((spec) =>
    table(
      spec.name,
      Object.fromEntries(
        Object.values(spec.columns).map((column) => [column, "text"]),
      ),
    ),
  );

const TEAMS = table("teams", {
  id: "uuid",
  organization_id: "uuid",
  name: "text",
  slug: "text",
  description: "text",
  status: "text",
  created_by: "uuid",
  created_at: "timestamptz",
  updated_at: "timestamptz",
});

const MEMBERS = table("team_members", {
  team_id: "uuid",
  user_id: "uuid",
  organization_id: "uuid",
  created_at: "timestamptz",
});

describe("proposeAdoption", () => {
  it("maps a block onto tables under its default names, guessing renamed columns", async () => {
    const proposal = await proposeAdoption("teams", [TEAMS, MEMBERS]);

    expect(proposal.errors).toEqual([]);
    expect(proposal.entry).toEqual({
      tables: { teams: "public.teams", members: "public.team_members" },
      columns: {
        teams: { tenant: "organization_id" },
        members: { employee: null, tenant: "organization_id" },
      },
    });
    expect(proposal.tables[0]?.columns).toContainEqual({
      logical: "tenant",
      column: "organization_id",
      by: "alias",
    });
  });

  it("assigns the tables in --from to the logical tables they match best", async () => {
    const squads = { ...TEAMS, schema: "app", name: "squads" };

    const proposal = await proposeAdoption("teams", [squads, MEMBERS], {
      from: ["app.squads"],
    });

    expect(proposal.entry.tables).toEqual({
      teams: "app.squads",
      members: "public.team_members",
    });
  });

  it("maps optional columns the table lacks to null, and warns that the block adds required ones", async () => {
    const organizations = table("organizations", {
      id: "uuid",
      name: "text",
      created_at: "timestamptz",
      updated_at: "timestamptz",
    });

    const proposal = await proposeAdoption("organizations", [organizations]);

    expect(proposal.errors).toEqual([]);
    expect(proposal.entry.columns?.["organizations"]).toMatchObject({
      createdBy: null,
      deletedAt: null,
    });

    const missing = await proposeAdoption("teams", [
      table("teams", { id: "uuid", organization_id: "uuid" }),
      MEMBERS,
    ]);

    expect(missing.errors).toEqual([]);
    expect(missing.warnings).toContain(
      "public.teams has no column for teams.name, so the block's migration adds name. Map blocks.teams.columns.teams.name instead when another column holds it.",
    );
    expect(missing.entry.columns?.["teams"]).not.toHaveProperty("name");
  });

  it("suggests ownTablePolicies app when an adopted table has permissive policies of its own", async () => {
    const organizations = (
      policies: NonNullable<ExistingTable["policies"]>,
    ): ExistingTable => ({
      ...table("organizations", {
        id: "uuid",
        name: "text",
        created_at: "timestamptz",
        updated_at: "timestamptz",
      }),
      policies,
    });

    const own = await proposeAdoption("organizations", [
      organizations([
        { name: "organizations_member_select", permissive: true },
        { name: "bsb_tenant_scope", permissive: false },
      ]),
    ]);

    expect(own.entry).not.toHaveProperty("ownTablePolicies");
    expect(own.warnings).toContainEqual(
      expect.stringContaining(
        'public.organizations already has permissive policies of your own. To keep the block\'s bsb_ policies off it, set blocks.organizations.ownTablePolicies: "app"',
      ),
    );

    for (const proposal of [
      await proposeAdoption("organizations", [
        organizations([{ name: "bsb_organizations_select", permissive: true }]),
      ]),
      await proposeAdoption(
        "organizations",
        [organizations([{ name: "mine", permissive: true }])],
        { blocks: { organizations: { ownTablePolicies: "block" } } },
      ),
    ]) {
      expect(proposal.warnings.join("\n")).not.toContain("ownTablePolicies");
    }
  });

  it("reports an enum column the block computes text for, and takes one it casts or writes literals to", async () => {
    const enumColumn = (
      existing: ExistingTable,
      name: string,
      udt: string,
    ): ExistingTable => ({
      ...existing,
      columns: existing.columns.map((column) =>
        column.name === name
          ? { name, udt, isEnum: true, typeSchema: "public" }
          : column,
      ),
    });

    const sequences = table("number_sequences", {
      tenant_id: "uuid",
      entity: "text",
      period: "text",
      last_number: "int8",
      created_at: "timestamptz",
      updated_at: "timestamptz",
    });

    expect(
      (
        await proposeAdoption("numbering", [
          enumColumn(sequences, "period", "fiscal_period"),
        ])
      ).errors,
    ).toEqual([
      expect.stringContaining(
        "public.number_sequences.period (sequences.period), which is the enum public.fiscal_period",
      ),
    ]);
    expect(
      (
        await proposeAdoption("numbering", [
          enumColumn(sequences, "entity", "subject_type"),
        ])
      ).errors,
    ).toEqual([]);
    expect(
      (
        await proposeAdoption("teams", [
          enumColumn(TEAMS, "status", "team_status"),
          MEMBERS,
        ])
      ).errors,
    ).toEqual([]);

    const profiles = await proposeAdoption("profiles", [
      enumColumn(
        enumColumn(
          table("profiles", {
            id: "uuid",
            email: "text",
            username: "text",
            locale: "text",
          }),
          "username",
          "app_handle",
        ),
        "locale",
        "app_locale",
      ),
    ]);

    expect(profiles.errors).toEqual([]);
    expect(profiles.entry.columns?.["profiles"]).toMatchObject({
      username: null,
    });
    expect(profiles.entry.columns?.["profiles"]?.["locale"]).toBeUndefined();
    expect(profiles.warnings).toContainEqual(
      expect.stringContaining("public.profiles.username is an enum"),
    );
    expect(profiles.warnings).not.toContainEqual(
      expect.stringContaining("public.profiles.locale is an enum"),
    );
  });

  it("takes the id type from the tenant column", async () => {
    const proposal = await proposeAdoption("teams", [
      {
        ...TEAMS,
        columns: TEAMS.columns.map((c) =>
          c.name === "organization_id" ? { ...c, udt: "int8" } : c,
        ),
      },
      {
        ...MEMBERS,
        columns: MEMBERS.columns.map((c) =>
          c.name === "organization_id" ? { ...c, udt: "int8" } : c,
        ),
      },
    ]);

    expect(proposal.entry.idType).toBe("bigint");

    const set = await proposeAdoption("teams", [TEAMS, MEMBERS], {
      blocks: { teams: { idType: "uuid", options: {} } },
    });

    expect(set.entry.idType).toBe("uuid");
  });

  it("reports tables it can't find or match", async () => {
    expect(
      (await proposeAdoption("teams", [MEMBERS], { from: ["public.nope"] }))
        .errors,
    ).toEqual(["public.nope is not a table or view in the database."]);
    expect((await proposeAdoption("teams", [])).errors).toEqual([
      "None of the teams tables (teams, team_members) is in the database. Pass yours with --tables.",
    ]);

    const unrelated = table("invoices", { total: "numeric" });

    expect(
      (
        await proposeAdoption("teams", [unrelated, TEAMS, MEMBERS], {
          from: ["invoices"],
        })
      ).errors,
    ).toEqual([
      "public.invoices matches none of the teams tables (teams, members).",
    ]);
  });

  it("refuses blocks that create all their tables", async () => {
    expect((await proposeAdoption("workflow-sdk", [])).errors[0]).toContain(
      "workflow-sdk creates all its tables. Blocks that can run over yours: ",
    );
    expect((await proposeAdoption("nope", [])).errors).toEqual([
      "nope is not a block. See `better-supabase blocks list`.",
    ]);
    expect(adoptableBlocks()).toContain("teams");
  });

  it("reports what the module refuses in the merged entry", async () => {
    const proposal = await proposeAdoption("teams", [TEAMS, MEMBERS], {
      blocks: { teams: { options: { nope: true } } },
    });

    expect(proposal.errors).toEqual([
      expect.stringContaining('blocks.teams.options: unknown option "nope"'),
    ]);
  });

  it("warns about migration-only options the entry keeps", async () => {
    const proposal = await proposeAdoption("outbox", defaults("outbox"), {
      blocks: { outbox: { options: { defaultSource: "crm" } } },
    });

    expect(proposal.errors).toEqual([]);
    expect(proposal.warnings).toEqual([
      'blocks.outbox.options.defaultSource is "crm". It fills a source for events emitted without one.',
    ]);
  });
});

describe("hasDefaultTable", () => {
  it("finds a block's tables by their default names in the given schemas", () => {
    expect(hasDefaultTable("teams", [MEMBERS])).toBe(true);
    expect(hasDefaultTable("teams", [MEMBERS], ["app"])).toBe(false);
    expect(hasDefaultTable("nope", [MEMBERS])).toBe(false);
  });
});

describe("existingTables", () => {
  it("keeps tables and views", () => {
    const base = { schema: "public", columns: [] };

    // SAFETY: only the fields existingTables reads are set.
    const tables = [
      { ...base, name: "a", kind: "table" },
      { ...base, name: "b", kind: "view" },
    ] as unknown as CatalogTable[];

    expect(existingTables(tables).map((t) => t.name)).toEqual(["a", "b"]);
  });
});

describe("proposeAdoption over a view", () => {
  const view = (columns: Record<string, string>): ExistingTable => ({
    ...table("organization_memberships", columns),
    kind: "view",
    updatable: false,
  });

  const MEMBERSHIPS_VIEW = view({
    organization_id: "uuid",
    user_id: "uuid",
    role: "text",
    created_at: "timestamptz",
  });

  it("maps a block table to a view at its name", async () => {
    const proposal = await proposeAdoption("memberships", [MEMBERSHIPS_VIEW], {
      from: ["public.organization_memberships"],
    });

    expect(proposal.errors).toEqual([]);
    expect(proposal.entry.tables).toEqual({
      memberships: "public.organization_memberships",
    });
    // A view can't take the columns, so the block leaves them out unmapped.
    expect(proposal.entry.columns?.["memberships"]).toBeUndefined();
  });

  it("refuses a view without a required column", async () => {
    const proposal = await proposeAdoption(
      "memberships",
      [
        view({
          organization_id: "uuid",
          user_id: "uuid",
          created_at: "timestamptz",
        }),
      ],
      { from: ["public.organization_memberships"] },
    );

    expect(proposal.errors).toEqual([
      expect.stringContaining(
        "public.organization_memberships is a view with no column for memberships.role",
      ),
    ]);
  });
});

describe("describeProposal", () => {
  it("lists each table and column, then the report", async () => {
    const lines = describeProposal(
      await proposeAdoption("teams", [
        table("teams", { id: "uuid", organization_id: "uuid" }),
        MEMBERS,
      ]),
    );

    expect(lines).toContain("  teams: public.teams");
    expect(lines).toContain("    tenant       organization_id (guessed)");
    expect(lines).toContain("    name         name (the block adds it)");
    expect(lines.some((line) => line.startsWith("  warn   "))).toBe(true);
  });
});
