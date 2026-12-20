import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { TestUser } from "./block-session.ts";

import { createSso } from "../../src/blocks/sso/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { moduleBody } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const MODULES = ["organizations", "sso"];

/** A SCIM group with one linked user in it; returns the group's id. */
async function push(
  s: BlockSession,
  tenant: string,
  user: TestUser,
  displayName: string,
): Promise<string> {
  await s.service();

  const saved = await s.value<{ id: string }>(
    "better_supabase.scim_save_user($1, null, $2)",
    [tenant, { userName: `${tenant}-${user.email}`, active: true }],
  );

  await s.client.query(
    "update better_supabase.scim_users set user_id = $1 where id = $2",
    [user.id, saved.id],
  );

  const group = await s.value<{ id: string }>(
    "better_supabase.scim_save_group($1, null, $2)",
    [tenant, { displayName, members: [saved.id] }],
  );

  return group.id;
}

const roleIn = (s: BlockSession, tenant: string, user: TestUser) =>
  s.value<string | null>(
    "(select role::text from better_supabase.memberships where organization_id = $1 and user_id = $2)",
    [tenant, user.id],
  );

describe.skipIf(!live)("SCIM group roles per organization", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  const run = async (
    options: Readonly<Record<string, unknown>>,
    check: (s: BlockSession) => Promise<void>,
  ) => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES, { modules: { sso: { options } } });
      await check(s);
    } finally {
      await s.close();
    }
  };

  it("grants no role by name, and the role each organization chose", async () => {
    await run({}, async (s) => {
      const owner = await s.user("owner");
      const user = await s.user("user");
      const first = await s.organization(owner);
      const second = await s.organization(owner);
      const inFirst = await push(s, first, user, "Admin");
      const inSecond = await push(s, second, user, "Admin");

      expect(await roleIn(s, first, user)).toBe("member");

      const sso = createSso({ transport: sqlTransport(s.sql) });
      await s.as(owner);

      expect(
        await sso
          .updateGroupRole({
            organizationId: first,
            groupId: inFirst,
            role: "admin",
          })
          .orThrow(),
      ).toEqual({
        groupId: inFirst,
        displayName: "Admin",
        role: "admin",
        mapped: true,
      });
      expect(await roleIn(s, first, user)).toBe("admin");
      expect(await roleIn(s, second, user)).toBe("member");
      expect(await sso.listGroupRoles(second).orThrow()).toEqual([
        {
          groupId: inSecond,
          displayName: "Admin",
          role: undefined,
          mapped: false,
        },
      ]);

      // A later push from the identity provider keeps the mapping.
      await s.service();
      await s.client.query(
        "select better_supabase.scim_save_group($1, $2, $3)",
        [
          first,
          inFirst,
          {
            displayName: "Renamed",
            members: await s.value(
              "(select jsonb_agg(scim_user_id) from better_supabase.scim_group_members where group_id = $1)",
              [inFirst],
            ),
          },
        ],
      );

      expect(await roleIn(s, first, user)).toBe("admin");

      await s.as(owner);
      await sso
        .updateGroupRole({
          organizationId: first,
          groupId: inFirst,
          role: null,
        })
        .orThrow();

      expect(await roleIn(s, first, user)).toBe("member");
    });
  });

  it("refuses another organization's group, the owner role and other members", async () => {
    await run({}, async (s) => {
      const owner = await s.user("owner");
      const member = await s.user("member");
      const first = await s.organization(owner, { member });
      const second = await s.organization(await s.user("other"));
      const group = await push(s, second, await s.user("user"), "Admin");
      const sso = createSso({ transport: sqlTransport(s.sql) });

      const hintOf = async (organizationId: string, role: string) =>
        (await sso.updateGroupRole({ organizationId, groupId: group, role }))
          .error?.hint;

      await s.as(owner);

      expect(await hintOf(first, "admin")).toBe("SCIM_NOT_FOUND");
      expect(await hintOf(second, "admin")).toBe("SSO_FORBIDDEN");
      expect(await hintOf(first, "owner")).toBe("SSO_ROLE_INVALID");

      await s.as(member);

      expect(await hintOf(first, "admin")).toBe("SSO_FORBIDDEN");
    });
  });

  it("matches by name only with groupRolesByName, below a mapping", async () => {
    await run(
      { groupRolesByName: true, groupRoles: { Leads: "admin" } },
      async (s) => {
        const owner = await s.user("owner");
        const user = await s.user("user");
        const tenant = await s.organization(owner);
        const group = await push(s, tenant, user, "Leads");

        expect(await roleIn(s, tenant, user)).toBe("admin");

        const sso = createSso({ transport: sqlTransport(s.sql) });
        await sso
          .updateGroupRole({
            organizationId: tenant,
            groupId: group,
            role: "member",
          })
          .orThrow();

        expect(await roleIn(s, tenant, user)).toBe("member");
      },
    );
  });

  it("turns the roles groups had by name into mappings on upgrade from 3", async () => {
    await run({}, async (s) => {
      const owner = await s.user("owner");
      const user = await s.user("user");
      const tenant = await s.organization(owner);
      const admin = await push(s, tenant, user, "Admin");
      const plain = await push(s, tenant, await s.user("plain"), "Sales");

      // The schema as sso 3 left it, with the role it matched by name.
      await s.client.query(`
        drop table better_supabase.scim_group_roles cascade;
        drop function better_supabase.scim_group_role(uuid, uuid);
        create or replace function better_supabase.scim_group_role(display_name text) returns text
          language sql immutable as $$ select case when lower(display_name) = 'admin' then 'admin' end $$;
      `);
      await s.client.query(
        "update better_supabase.scim_groups set role = 'admin' where id = $1",
        [admin],
      );

      const [plan] = upgradePlan([{ module: "sso", version: 3 }]);

      expect(plan!.steps).toHaveLength(1);

      for (const step of plan!.steps) {
        await s.client.query(step.sql);
      }

      await s.client.query(moduleBody("sso", { rerunnable: true })!);

      expect(
        await s.rows(
          "select group_id, tenant_id, role from better_supabase.scim_group_roles where tenant_id = $1",
          [tenant],
        ),
      ).toEqual([{ group_id: admin, tenant_id: tenant, role: "admin" }]);
      expect(
        await s.value("better_supabase.scim_group_role($1, $2)", [
          tenant,
          plain,
        ]),
      ).toBeNull();
      expect(
        await s.value(
          "to_regprocedure('better_supabase.scim_group_role(text)')::text",
        ),
      ).toBeNull();
    });
  });
});
