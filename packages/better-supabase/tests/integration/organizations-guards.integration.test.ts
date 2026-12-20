import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

/** The app's own memberships table in its own schema, with text roles. */
async function teamSchema(s: BlockSession): Promise<string> {
  const schema = `bsb_team_${crypto.randomUUID().slice(0, 8)}`;
  await s.client.query(`
    create schema ${schema};
    create table ${schema}.team_members (
      organization_id uuid not null,
      user_id uuid not null references auth.users (id) on delete cascade,
      role text not null,
      primary key (organization_id, user_id)
    );
  `);

  return schema;
}

function overTeam(
  schema: string,
  organizations: Record<string, unknown> = {},
): BlockSqlLayout {
  return {
    ownTables: { [`${schema}.team_members`]: "app.sql" },
    modules: {
      permissions: { schema },
      memberships: {
        schema,
        tables: { memberships: `${schema}.team_members` },
        columns: { memberships: { updatedAt: null, lastUsedAt: null } },
      },
      organizations: { schema, ...organizations },
    },
  };
}

describe.skipIf(!live)("organizations member guards", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("checks the own-role rule and can_assign in update_member_role under an external guard", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = await teamSchema(s);
      // An external guard, like an authorization system's assignment trigger,
      // that checks client writes only, so it never sees a security definer function's.
      await s.client.query(`
        create function ${schema}.client_guard() returns trigger language plpgsql as $$
        begin
          if current_user not in ('anon', 'authenticated') then
            return new;
          end if;
          raise exception 'clients may not write memberships';
        end;
        $$;
        create trigger client_guard before insert or update on ${schema}.team_members
          for each row execute function ${schema}.client_guard();
      `);
      await s.install(
        ["organizations"],
        overTeam(schema, { options: { assignmentGuard: "external" } }),
      );
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const member = await s.user("member");
      await s.as(owner);

      const organization = await s.value<string>(
        `${schema}.create_organization($1)`,
        [{ name: "Guarded", slug: `guarded-${owner.id.slice(0, 8)}` }],
      );

      await s.client.query(
        `insert into ${schema}.team_members (organization_id, user_id, role) values ($1, $2, 'admin'), ($1, $3, 'member')`,
        [organization, admin.id, member.id],
      );

      const role = (user: { id: string }) =>
        s.value<string>(
          `(select role from ${schema}.team_members where organization_id = $1 and user_id = $2)`,
          [organization, user.id],
        );

      await s.as(admin);

      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'member')`, [
          organization,
          owner.id,
        ]),
      ).toBe("ORGANIZATION_ROLE_CEILING");
      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'owner')`, [
          organization,
          member.id,
        ]),
      ).toBe("ORGANIZATION_ROLE_CEILING");
      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'member')`, [
          organization,
          admin.id,
        ]),
      ).toBe("ORGANIZATION_SELF_ROLE");
      expect(await role(owner)).toBe("owner");

      await s.value(`${schema}.update_member_role($1, $2, 'viewer')`, [
        organization,
        member.id,
      ]);

      expect(await role(member)).toBe("viewer");

      await s.as(owner);

      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'admin')`, [
          organization,
          owner.id,
        ]),
      ).toBe("ORGANIZATION_SELF_ROLE");

      await s.value(`${schema}.update_member_role($1, $2, 'owner')`, [
        organization,
        member.id,
      ]);

      expect(await role(member)).toBe("owner");

      // The identity checks keep their own trigger under an external guard,
      // and it runs before the app's.
      await s.client.query(`
        grant update on ${schema}.team_members to authenticated;
        create policy bsb_test_update on ${schema}.team_members for update to authenticated
          using (true) with check (true);
      `);
      await s.asRole(admin);

      expect(
        await s.hint(
          `update ${schema}.team_members set user_id = $3 where organization_id = $1 and user_id = $2`,
          [organization, member.id, admin.id],
        ),
      ).toBe("ORGANIZATION_MEMBER_IDENTITY");
    } finally {
      await s.close();
    }
  });

  it("checks client writes only, so the app's own security definer functions write memberships", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations"]);
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const member = await s.user("member");
      const newcomer = await s.user("newcomer");
      const organization = await s.organization(owner, { admin, member });
      const schema = `bsb_app_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(`
        create schema ${schema};
        grant usage on schema ${schema} to authenticated;
        create function ${schema}.seat(organization uuid, member uuid, role text) returns void
        language sql security definer set search_path = '' as $$
          insert into better_supabase.memberships (organization_id, user_id, role)
          values (organization, member, role)
        $$;
        grant execute on function ${schema}.seat(uuid, uuid, text) to authenticated;
        grant update on better_supabase.memberships to authenticated;
        create policy bsb_test_update on better_supabase.memberships for update to authenticated
          using (true) with check (true);
      `);

      const role = (user: { id: string }) =>
        s.value<string>(
          "(select role from better_supabase.memberships where organization_id = $1 and user_id = $2)",
          [organization, user.id],
        );

      await s.asRole(admin);
      await s.value(`${schema}.seat($1, $2, 'owner')`, [
        organization,
        newcomer.id,
      ]);

      const update = (user: { id: string }, value: string) =>
        s.hint(
          "update better_supabase.memberships set role = $3 where organization_id = $1 and user_id = $2",
          [organization, user.id, value],
        );

      expect(await update(owner, "member")).toBe("ORGANIZATION_ROLE_CEILING");
      expect(await update(admin, "viewer")).toBe("ORGANIZATION_SELF_ROLE");
      expect(await update(member, "viewer")).toBe("no error");

      await s.service();

      expect(await role(newcomer)).toBe("owner");
      expect(await role(member)).toBe("viewer");
      expect(await role(owner)).toBe("owner");
    } finally {
      await s.close();
    }
  });

  it("refuses a client write that moves a membership to another user or tenant, or inserts one", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations"]);
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const organization = await s.organization(owner, { admin, member });
      const other = await s.organization(owner, { admin });
      // An app policy that lets members write membership rows, as an app's own
      // member-update rule would.
      await s.client.query(`
        grant insert, update on better_supabase.memberships to authenticated;
        create policy bsb_test_insert on better_supabase.memberships for insert to authenticated
          with check (true);
        create policy bsb_test_update on better_supabase.memberships for update to authenticated
          using (true) with check (true);
      `);

      await s.asRole(admin);

      const move = (column: string, value: string) =>
        s.hint(
          `update better_supabase.memberships set ${column} = $3 where organization_id = $1 and user_id = $2`,
          [organization, member.id, value],
        );

      expect(await move("user_id", outsider.id)).toBe(
        "ORGANIZATION_MEMBER_IDENTITY",
      );
      expect(await move("organization_id", other)).toBe(
        "ORGANIZATION_MEMBER_IDENTITY",
      );
      expect(
        await s.hint(
          "insert into better_supabase.memberships (organization_id, user_id, role) values ($1, $2, 'viewer')",
          [organization, outsider.id],
        ),
      ).toBe("ORGANIZATION_MEMBER_INSERT");
      // A role change through the same policy still goes to the role guard.
      expect(await move("role", "viewer")).toBe("no error");

      // The block's own functions still seat and move members.
      await s.as(owner);

      expect(
        await s.hint("better_supabase.update_member_role($1, $2, 'member')", [
          organization,
          member.id,
        ]),
      ).toBe("no error");
    } finally {
      await s.close();
    }
  });

  it("lets a client insert a membership only with the named insert key for that organization", async () => {
    const s = await BlockSession.open(pool);

    try {
      // The admin role holds members.update_role, a plain member does not.
      await s.install(["organizations"], {
        modules: {
          organizations: {
            permissions: { insertMember: "members.update_role" },
          },
        },
      });
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const member = await s.user("member");
      const elsewhere = await s.user("elsewhere");
      const newcomer = await s.user("newcomer");
      const climber = await s.user("climber");
      const organization = await s.organization(owner, { admin, member });
      const other = await s.organization(elsewhere, { member: admin });
      await s.client.query(`
        grant insert on better_supabase.memberships to authenticated;
        create policy bsb_test_insert on better_supabase.memberships for insert to authenticated
          with check (true);
      `);

      const insert = (tenant: string, user: { id: string }, role: string) =>
        s.hint(
          "insert into better_supabase.memberships (organization_id, user_id, role) values ($1, $2, $3)",
          [tenant, user.id, role],
        );

      await s.asRole(admin);

      expect(await insert(organization, newcomer, "viewer")).toBe("no error");
      // The role ceiling still applies to an inserted row.
      expect(await insert(organization, climber, "owner")).toBe(
        "ORGANIZATION_ROLE_CEILING",
      );
      // The key counts only for the row's own organization.
      expect(await insert(other, climber, "viewer")).toBe(
        "ORGANIZATION_MEMBER_INSERT",
      );

      await s.asRole(member);

      expect(await insert(organization, climber, "viewer")).toBe(
        "ORGANIZATION_MEMBER_INSERT",
      );

      // Nobody seats themselves into an organization where they hold nothing.
      await s.asRole(climber);

      expect(await insert(organization, climber, "viewer")).toBe(
        "ORGANIZATION_MEMBER_INSERT",
      );
    } finally {
      await s.close();
    }
  });

  it("transfers ownership in one statement and refuses a disabled new owner", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = await teamSchema(s);
      // A transfer-only guard: a statement may not change how many
      // owners an organization has.
      await s.client.query(`
        create table ${schema}.profiles (id uuid primary key, disabled_at timestamptz);
        create function ${schema}.owner_count() returns trigger language plpgsql as $$
        begin
          if (select count(*) from old_rows where role = 'owner') <> (select count(*) from new_rows where role = 'owner') then
            raise exception 'transfer only' using hint = 'OWNER_COUNT';
          end if;
          return null;
        end;
        $$;
        create trigger owner_count after update on ${schema}.team_members
          referencing old table as old_rows new table as new_rows
          for each statement execute function ${schema}.owner_count();
      `);
      const layout = overTeam(schema);
      await s.install(["organizations"], {
        ...layout,
        modules: {
          ...layout.modules,
          permissions: {
            schema,
            disabled: { user: `${schema}.profiles.disabled_at` },
          },
        },
      });
      const owner = await s.user("owner");
      const admin = await s.user("admin");
      const disabled = await s.user("disabled");
      await s.client.query(
        `insert into ${schema}.profiles (id, disabled_at) values ($1, null), ($2, null), ($3, now())`,
        [owner.id, admin.id, disabled.id],
      );
      await s.as(owner);

      const organization = await s.value<string>(
        `${schema}.create_organization($1)`,
        [{ name: "Transfer", slug: `transfer-${owner.id.slice(0, 8)}` }],
      );

      await s.client.query(
        `insert into ${schema}.team_members (organization_id, user_id, role) values ($1, $2, 'admin'), ($1, $3, 'member')`,
        [organization, admin.id, disabled.id],
      );

      expect(
        await s.hint(`${schema}.transfer_ownership($1, $2)`, [
          organization,
          disabled.id,
        ]),
      ).toBe("ORGANIZATION_FORBIDDEN");
      expect(
        await s.value(`${schema}.transfer_ownership($1, $2)`, [
          organization,
          admin.id,
        ]),
      ).toBe(true);
      expect(
        await s.rows(
          `select user_id::text as user, role from ${schema}.team_members where organization_id = $1 order by role`,
          [organization],
        ),
      ).toEqual([
        { user: owner.id, role: "admin" },
        { user: disabled.id, role: "member" },
        { user: admin.id, role: "owner" },
      ]);
    } finally {
      await s.close();
    }
  });

  it("deletes through data-lifecycle, or not at all, with deleteMode", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "data-lifecycle"], {
        modules: { organizations: { options: { deleteMode: "lifecycle" } } },
      });
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      await s.as(owner);

      expect(
        await s.value("better_supabase.delete_organization($1)", [
          organization,
        ]),
      ).toBe(true);

      await s.service();

      expect(
        await s.value<{ purge_at: string } | null>(
          "better_supabase.organization_deletion($1)",
          [organization],
        ),
      ).toMatchObject({ purge_at: expect.any(String) });
      expect(
        await s.value(
          "(select count(*)::int from better_supabase.organizations where id = $1)",
          [organization],
        ),
      ).toBe(1);

      await s.install(["organizations"], {
        modules: { organizations: { options: { deleteMode: "none" } } },
      });

      expect(
        await s.value(
          "to_regprocedure('better_supabase.delete_organization(uuid)') is null",
        ),
      ).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("records the deletion in the app's own audit log with its own categories", async () => {
    const s = await BlockSession.open(pool);

    try {
      const log = `public.bsb_activity_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(`
        create table ${log} (
          id bigint generated always as identity primary key,
          organization_id uuid,
          occurred_at timestamptz not null default now(),
          event_type text, outcome text, source text, target_type text,
          record_id text, actor_id uuid, metadata jsonb,
          category text not null check (category in ('tenancy', 'admin', 'data', 'system'))
        );`);

      const audit = (options: Record<string, unknown>) => ({
        tables: { log },
        columns: {
          log: {
            tenant: "organization_id",
            table: null,
            op: null,
            old: null,
            new: null,
            changed: null,
            actorRole: null,
            impersonatedBy: null,
            impersonationReason: null,
            supportSession: null,
            idempotencyKey: null,
          },
        },
        options,
      });

      const owner = await s.user("owner");

      const categories = async (
        modules: NonNullable<BlockSqlLayout["modules"]>,
      ) => {
        await s.install(["organizations", "audit"], {
          ownTables: { [log]: "app.sql" },
          modules,
        });
        const organization = await s.organization(owner);
        await s.as(owner);
        await s.value("better_supabase.delete_organization($1)", [
          organization,
        ]);
        await s.service();
        await s.client.query("set constraints all immediate");

        return s.value<string>(
          `(select category from ${log} where organization_id = $1 and event_type = 'organization.deleted')`,
          [organization],
        );
      };

      expect(
        await categories({
          audit: audit({
            values: {
              category: { configuration: "tenancy", membership: "admin" },
            },
          }),
        }),
      ).toBe("tenancy");
    } finally {
      await s.close();
    }
  });

  it("lets platform staff change roles and remove members with platform keys, under can_assign", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = await teamSchema(s);
      const owner = await s.user("owner");
      const staff = await s.user("staff");
      const member = await s.user("member");
      await s.client.query(`
        create function ${schema}.organization_ids_with(permission text) returns setof uuid
          language sql stable as $$
            select m.organization_id from ${schema}.team_members m
            where m.user_id = auth.uid() and m.role = 'owner' $$;
        create function ${schema}.is_platform(permission text) returns boolean
          language sql stable as $$
            select auth.uid() = '${staff.id}' and permission in ('platform.members.update_role', 'platform.members.remove') $$;
      `);

      const layout = (permissions: Record<string, string>): BlockSqlLayout => ({
        accessProvider: {
          name: "test",
          scope: "organization",
          idType: "uuid",
          functions: {
            idsWith: `${schema}.{scope}_ids_with({permission})`,
            isPlatform: `${schema}.is_platform({permission})`,
          },
        },
        ownTables: { [`${schema}.team_members`]: "app.sql" },
        modules: {
          ...overTeam(schema).modules,
          permissions: {
            model: "provider",
            // Staff may assign every role but owner; members follow ownership.
            functions: { canAssign: `{role} <> 'owner'` },
          },
          organizations: { schema, permissions },
        },
      });

      await s.install(["organizations"], layout({}));
      await s.as(owner);

      const organization = await s.value<string>(
        `${schema}.create_organization($1)`,
        [{ name: "Staffed", slug: `staffed-${owner.id.slice(0, 8)}` }],
      );

      await s.client.query(
        `insert into ${schema}.team_members values ($1, $2, 'member')`,
        [organization, member.id],
      );
      await s.as(staff);

      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'admin')`, [
          organization,
          member.id,
        ]),
      ).toBe("ORGANIZATION_FORBIDDEN");

      await s.install(
        ["organizations"],
        layout({
          updateRolePlatform: "platform.members.update_role",
          removeMemberPlatform: "platform.members.remove",
        }),
      );
      await s.as(staff);

      expect(
        await s.value(`${schema}.update_member_role($1, $2, 'admin')`, [
          organization,
          member.id,
        ]),
      ).toBe(true);
      expect(
        await s.hint(`${schema}.update_member_role($1, $2, 'owner')`, [
          organization,
          member.id,
        ]),
      ).toBe("ORGANIZATION_ROLE_CEILING");
      expect(
        await s.value(`${schema}.delete_member($1, $2)`, [
          organization,
          member.id,
        ]),
      ).toBe(true);
      expect(
        await s.hint(`${schema}.delete_member($1, $2)`, [
          organization,
          owner.id,
        ]),
      ).toBe("ORGANIZATION_ROLE_CEILING");
    } finally {
      await s.close();
    }
  });
});
