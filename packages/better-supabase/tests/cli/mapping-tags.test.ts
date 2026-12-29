import { describe, expect, it } from "vitest";

import type { ResolvedConfig } from "../../src/config/index.ts";

import {
  configWithMappingTags,
  resolvedWithMappingTags,
  withMappingTags,
} from "../../src/cli/mapping-tags.ts";
import { resolveConfig } from "../../src/config/index.ts";
import {
  blockTables,
  moduleLayout,
  renderBlocks,
} from "../../src/sql/index.ts";
import { mappingTagsFrom } from "../helpers/facts.ts";

const sql = `comment on table public.members is 'Seats. @bsb block-table=memberships.memberships';
comment on column public.members.org_id is '@bsb column=tenant';
comment on table other.skipped is '@bsb block-table=memberships.roles';`;

describe("mapping tags", async () => {
  const tags = await mappingTagsFrom([sql], ["public"]);

  it("reads a table and its tagged columns", () => {
    expect(tags).toEqual({
      tables: { memberships: { memberships: "public.members" } },
      columns: { memberships: { memberships: { tenant: "org_id" } } },
    });
  });

  it("lets a config entry win and leaves other blocks alone", () => {
    const entry = { tables: { memberships: "x.y" }, columns: {} };
    const out = withMappingTags({ memberships: entry, tags: {} }, {}, tags);

    expect(out.modules).toMatchObject({
      memberships: { tables: { memberships: "x.y" } },
      tags: {},
    });
  });
});

describe("a block with only block-table tags", () => {
  it("gets no empty columns entry", async () => {
    const tags = await mappingTagsFrom(
      [
        "comment on table public.labels is '@bsb block-table=tags.definitions';",
      ],
      ["public"],
    );

    const entry = { tables: { assignments: "public.labelled" } };

    const { modules, instances } = withMappingTags(
      { tags: entry },
      { tags: { block: "tags", config: entry } },
      tags,
    );

    const expected = {
      tables: { assignments: "public.labelled", definitions: "public.labels" },
    };

    expect(modules.tags).toStrictEqual(expected);
    expect(instances.tags.config).toStrictEqual(expected);
  });
});

describe("a tagged block without a modules entry", async () => {
  const tags = await mappingTagsFrom([sql], ["public"]);

  const mapping = {
    tables: { memberships: "public.members" },
    columns: { memberships: { tenant: "org_id" } },
  };

  it("gets one from its default instance, and other blocks get none", () => {
    const { modules } = withMappingTags(
      {},
      {
        memberships: { block: "memberships", config: { idType: "uuid" } },
        tags: { block: "tags", config: {} },
      },
      tags,
    );

    expect(modules).toStrictEqual({
      memberships: { idType: "uuid", ...mapping },
    });
  });

  it("stays out when the block is not installed under its own name", () => {
    const seats = { block: "memberships", config: {} };

    expect(withMappingTags({}, { seats }, tags)).toStrictEqual({
      modules: {},
      instances: { seats },
    });
  });
});

describe("configWithMappingTags", async () => {
  const tags = await mappingTagsFrom([sql], ["public"]);

  it("gives gen the tagged tables of a block and its default instance", () => {
    const config = resolveConfig(
      { blocks: { memberships: {}, permissions: {} } },
      "/project",
    );

    const tagged = configWithMappingTags(config, tags);

    expect(tagged.blocks["memberships"]?.tables).toMatchObject({
      memberships: "public.members",
    });
    expect(tagged.blocks["memberships"]?.columns).toMatchObject({
      memberships: { tenant: "org_id" },
    });
    expect(tagged.instances["memberships"]?.config).toMatchObject({
      tables: { memberships: "public.members" },
    });
    expect(configWithMappingTags(config, { tables: {}, columns: {} })).toBe(
      config,
    );
  });
});

describe("resolvedWithMappingTags", async () => {
  const companies = `comment on table public.accounts is '@bsb block-table=contacts.companies';
comment on column public.accounts.legal_name is '@bsb column=name';`;

  const tags = await mappingTagsFrom([companies], ["public"]);

  const sqlOf = (config: ResolvedConfig, layout = moduleLayout(config)) =>
    renderBlocks(config.blockNames, layout)
      .map((file) => `-- ${file.module}\n${file.contents}`)
      .join("\n");

  const withEntries = resolveConfig(
    {
      blocks: {
        contacts: {
          tables: { companies: "public.accounts" },
          columns: { companies: { name: "legal_name" } },
        },
        approvals: {},
      },
    },
    "/project",
  );

  const bare = resolveConfig(
    { blocks: { contacts: {}, approvals: {} } },
    "/project",
  );

  it("renders a tagged mapping as the config entry renders it, in every block", () => {
    const tagged = resolvedWithMappingTags(bare, tags);

    expect(tagged.subjects["company"]?.table).toBe("public.accounts");
    expect(sqlOf(tagged)).toBe(sqlOf(withEntries));
  });

  it("renders a tagged mapping the same for blocks listed by name", () => {
    const listed = resolveConfig(
      { blocks: ["contacts", "approvals"] },
      "/project",
    );

    const tagged = resolvedWithMappingTags(listed, tags);

    expect(tagged.blocks["contacts"]).toEqual({
      tables: { companies: "public.accounts" },
      columns: { companies: { name: "legal_name" } },
    });
    expect(blockTables(tagged).byBlock["contacts"]?.["companies"]?.table).toBe(
      "public.accounts",
    );
    expect(sqlOf(tagged)).toBe(sqlOf(withEntries));
  });

  it("reaches the blocks that read the registry, which the module map alone misses", () => {
    const layout = moduleLayout(bare);

    const modulesOnly = {
      ...layout,
      ...withMappingTags(layout.modules ?? {}, layout.instances ?? {}, tags),
    };

    expect(sqlOf(bare, modulesOnly)).toContain(
      `when 'company' then exists (select 1 from "better_supabase"."companies"`,
    );
    expect(sqlOf(resolvedWithMappingTags(bare, tags))).toContain(
      `when 'company' then exists (select 1 from "public"."accounts"`,
    );
  });

  it("keeps the registry as it was when the tags restate the config", () => {
    const restated = resolvedWithMappingTags(withEntries, tags);

    expect(restated).not.toBe(withEntries);
    expect(restated.subjects).toEqual(withEntries.subjects);
    expect(resolvedWithMappingTags(bare, { tables: {}, columns: {} })).toBe(
      bare,
    );
  });
});
