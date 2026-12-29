import { describe, expect, it } from "vitest";

import type { ResolvedConfig } from "../../src/config/index.ts";

import {
  configWithMappingTags,
  resolvedWithMappingTags,
  withMappingTags,
} from "../../src/cli/mapping-tags.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { moduleLayout, renderBlocks } from "../../src/sql/index.ts";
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

  it.each([
    ["only names", ["memberships", "permissions"]],
    ["names and objects", ["memberships", { block: "permissions" }]],
  ])("gives a list of %s the same blocks as a map", (_form, blocks) => {
    const map = resolveConfig(
      { blocks: { memberships: {}, permissions: {} } },
      "/project",
    );

    // SAFETY: each case is a form of `blocks` the config accepts.
    const list = resolveConfig({ blocks } as never, "/project");

    expect(configWithMappingTags(list, tags).blocks).toStrictEqual(
      configWithMappingTags(map, tags).blocks,
    );
  });

  it("adds no entry for a tagged block the config doesn't install", () => {
    const config = resolveConfig({ blocks: ["audit"] }, "/project");

    expect(configWithMappingTags(config, tags).blocks).not.toHaveProperty(
      "memberships",
    );
  });

  it("adds no entry for a composite block, which has no SQL module", () => {
    const config = resolveConfig(
      { blocks: ["memberships", "governance"] },
      "/project",
    );

    const tagged = configWithMappingTags(config, tags);

    expect(Object.keys(tagged.blocks)).toEqual(["memberships"]);
    expect(
      renderBlocks(tagged.blockNames, moduleLayout(tagged)).map(
        (file) => file.module,
      ),
    ).toEqual(expect.arrayContaining(["memberships", "audit"]));
  });

  it("adds no entry for a block installed only under another name", () => {
    const config = resolveConfig(
      { blocks: { labels: { block: "tags" } } },
      "/project",
    );

    const tagged = configWithMappingTags(config, {
      tables: { tags: { definitions: "public.labels" } },
      columns: {},
    });

    expect(tagged.blocks).toStrictEqual(config.blocks);
    expect(tagged.instances).toStrictEqual(config.instances);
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

  it("renders a tagged mapping of blocks listed by name as the config entry", () => {
    const listed = resolveConfig(
      { blocks: ["contacts", "approvals"] },
      "/project",
    );

    const tagged = resolvedWithMappingTags(listed, tags);

    expect(tagged.subjects["company"]?.table).toBe("public.accounts");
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
