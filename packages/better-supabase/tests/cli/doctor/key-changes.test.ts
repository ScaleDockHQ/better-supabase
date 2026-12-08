import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { checkedKeys } from "../../../src/cli/doctor/key-changes.ts";
import { moduleFiles } from "../../../src/cli/doctor/module-files.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { modulePermissionKeys } from "../../../src/sql/index.ts";
import { withProvider } from "../../fixtures/authorization-provider.ts";
import { moduleSnapshotFixture } from "../fixtures/library.ts";

const snapshot = await parseSnapshot(moduleSnapshotFixture);

describe("checkedKeys", () => {
  it("reads the known keys of each function and policy", () => {
    const sql = `
create or replace function app.create_team(tenant uuid) returns void language plpgsql as $$
begin
  if not app.can('tenant', tenant, 'team.create') then raise 'no'; end if;
  perform 'not a key';
end;
$$;
create or replace function app.create_team(tenant uuid, name text) returns void language sql as $$ select app.can('tenant', tenant, 'team.manage') $$;
create policy "teams read" on app.teams for select using (app.can('tenant', tenant_id, 'team.read'));
`;

    expect(
      checkedKeys(sql, new Set(["team.create", "team.manage", "team.read"])),
    ).toEqual(
      new Map([
        ["function app.create_team", new Set(["team.create", "team.manage"])],
        ['policy "teams read" on app.teams', new Set(["team.read"])],
      ]),
    );
  });
});

describe("block functions that will check another key (BS251)", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-keys-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const context = (
    actionKeys: Record<string, Record<string, string>>,
    permissions: Record<string, string> = {},
  ): DoctorContext => ({
    config: resolveConfig(
      {
        auth: {
          authorization: withProvider({ actionKeys: { blocks: actionKeys } }),
        },
        blocks: { permissions: { model: "provider" }, teams: { permissions } },
      },
      root,
    ),
    snapshot,
    configToml: undefined,
    envFiles: [],
    gitignore: "",
    sources: [],
  });

  const run = async (ctx: DoctorContext) =>
    (
      await runRules(
        ctx,
        RULES.filter((rule) => rule.code === "BS251"),
      )
    ).map((finding) => ({ target: finding.target, message: finding.message }));

  /** Writes the block files `ctx` renders, as an earlier `gen` would have. */
  async function install(ctx: DoctorContext): Promise<void> {
    for (const { file } of await moduleFiles(ctx)) {
      await mkdir(dirname(join(root, file.path)), { recursive: true });
      await writeFile(join(root, file.path), file.contents);
    }
  }

  it("lists the functions whose key changes, with the old and the new key", async () => {
    const manage = modulePermissionKeys({ teams: {} }, ["teams"]).find(
      (entry) => entry.module === "teams" && entry.action === "manage",
    )!.key;

    // Before 0.103.0 teams `create` fell back to the manage key whatever the
    // provider named; the installed files are that render.
    await install(context({}, { create: manage }));

    const findings = await run(context({ teams: { create: "team.create" } }));

    expect(findings).toContainEqual({
      target: expect.stringMatching(/:function \S+create_team"?$/u),
      message: expect.stringContaining(
        `checks "${manage}" today and will check "team.create" after`,
      ),
    });
    expect(
      findings.every((finding) => /create_team/u.test(finding.target!)),
    ).toBe(true);
  });

  it("is silent when the files match the render", async () => {
    const ctx = context({ teams: { create: "team.create" } });
    await install(ctx);

    expect(await run(ctx)).toEqual([]);
  });

  it("is silent before the first gen", async () => {
    expect(await run(context({ teams: { create: "team.create" } }))).toEqual(
      [],
    );
  });
});
