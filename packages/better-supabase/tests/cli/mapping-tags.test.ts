import { describe, expect, it } from "vitest";

import {
  configWithMappingTags,
  withMappingTags,
} from "../../src/cli/mapping-tags.ts";
import { resolveConfig } from "../../src/config/index.ts";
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
