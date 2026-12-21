import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type {
  BlockSqlAccessProvider,
  BlockSqlLayout,
} from "../../src/sql/module-types.ts";
import type { TestUser } from "./block-session.ts";

import { createCalendar } from "../../src/blocks/calendar/calendar.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const rows = (schema: string, resource: string): string => `
create function ${schema}.rows_${resource}(permission text, ids text[]) returns setof text
  language sql stable security definer set search_path = '' as $$
    select g.row_id from (
      select r.user_id, r.row_id, r.permission from ${schema}.row_grants r
      union all
      select m.user_id, r.row_id, r.permission from ${schema}.role_grants r
      join better_supabase.memberships m on m.role = r.role
      union all
      select t.user_id, r.row_id, r.permission from ${schema}.team_grants r
      join ${schema}.team_members t on t.team_id = r.team_id
    ) g
    where g.user_id = auth.uid()
      and g.permission = rows_${resource}.permission
      and (ids is null or g.row_id = any (ids))
      and not exists (select 1 from ${schema}.disabled d where d.user_id = g.user_id)
  $$;
create function ${schema}.rows_${resource}_for(p_user uuid, p_permission text) returns setof text
  language plpgsql volatile security definer set search_path = '' as $$
  declare
    v_claims text := pg_catalog.current_setting('request.jwt.claims', true);
  begin
    perform pg_catalog.set_config('request.jwt.claims',
      pg_catalog.jsonb_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
    return query select r from ${schema}.rows_${resource}(p_permission, null) r;
    perform pg_catalog.set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end
  $$;
revoke execute on function ${schema}.rows_${resource}_for(uuid, text) from public, anon, authenticated;`;

const provider = (schema: string): string => `
set local check_function_bodies = off;
create schema ${schema};
grant usage on schema ${schema} to anon, authenticated;
create table ${schema}.row_grants (user_id uuid, row_id text, permission text);
create table ${schema}.disabled (user_id uuid primary key);
create table ${schema}.role_grants (role text, row_id text, permission text);
create table ${schema}.team_members (team_id uuid, user_id uuid);
create table ${schema}.team_grants (team_id uuid, row_id text, permission text);
create function ${schema}.ids_with_for(p_user uuid, permission text) returns setof uuid
  language sql stable security definer set search_path = '' as $$
    select m.organization_id from better_supabase.memberships m
    where m.user_id = p_user
      and not exists (select 1 from ${schema}.disabled d where d.user_id = p_user)
  $$;
create function ${schema}.ids_with(permission text) returns setof uuid
  language sql stable security definer set search_path = '' as $$
    select ${schema}.ids_with_for(auth.uid(), permission)
  $$;
create function ${schema}.is_platform(permission text) returns boolean
  language sql stable as $$ select false $$;
create function ${schema}.is_platform_for(p_user uuid, permission text) returns boolean
  language sql stable as $$ select false $$;
${rows(schema, "agenda_calendar")}
${rows(schema, "file_node")}
create function ${schema}.readable(calendar_id uuid, user_id uuid) returns boolean
  language sql stable security definer set search_path = '' as $$
    select user_id = (select auth.uid())
      and calendar_id::text in (
        select ${schema}.rows_agenda_calendar('agendaCalendar.read', array[calendar_id::text])
      )
  $$;
grant execute on function ${schema}.readable(uuid, uuid) to authenticated;
create function ${schema}.node_role(node_id uuid, user_id uuid) returns text
  language sql stable security definer set search_path = '' as $$
    select case
      when user_id = (select auth.uid()) and node_id::text in (
        select ${schema}.rows_file_node('fileNode.update', array[node_id::text])
      ) then 'editor'
      when user_id = (select auth.uid()) and node_id::text in (
        select ${schema}.rows_file_node('fileNode.read', array[node_id::text])
      ) then 'viewer'
    end
  $$;
grant execute on function ${schema}.node_role(uuid, uuid) to authenticated;
set local check_function_bodies = on;
`;

const accessProvider = (schema: string): BlockSqlAccessProvider => ({
  name: "test",
  scope: "organization",
  idType: "uuid",
  functions: {
    idsWith: `${schema}.ids_with({permission})`,
    idsWithFor: `${schema}.ids_with_for({user}, {permission})`,
    isPlatform: `${schema}.is_platform({permission})`,
    isPlatformFor: `${schema}.is_platform_for({user}, {permission})`,
    rowsWith: `${schema}.rows_{resource}({permission}, {ids})`,
    rowsWithFor: `${schema}.rows_{resource}_for({user}, {permission})`,
  },
});

const layout = (schema: string): BlockSqlLayout => ({
  modules: {
    permissions: { model: "provider" },
    calendar: {
      schema: "calendar_rows",
      options: {
        access: true,
        accessFunctions: {
          read: { rows: "agenda_calendar", key: "agendaCalendar.read" },
          write: { rows: "agenda_calendar", key: "agendaCalendar.update" },
        },
      },
    },
  },
  accessProvider: accessProvider(schema),
});

describe.skipIf(!live)("block access over the provider's row grants", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("answers calendar access like a hand-written adapter, for the caller only", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = `rows_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(provider(schema));
      await s.install(["organizations", "share-links", "calendar"], {
        ...layout(schema),
      });

      const owner = await s.user("owner");
      const alice = await s.user("alice");
      const bob = await s.user("bob");
      const org = await s.organization(owner, { admin: alice, admin2: bob });

      const calendar = createCalendar({
        transport: sqlTransport(s.sql),
        schema: "calendar_rows",
      });

      await s.service();

      const { id: granted } = await calendar
        .createCalendar({ organizationId: org, name: "Granted" })
        .orThrow();

      const { id: other } = await calendar
        .createCalendar({ organizationId: org, name: "Other" })
        .orThrow();

      await s.client.query(
        `insert into ${schema}.row_grants values ($1, $2, 'agendaCalendar.read')`,
        [alice.id, granted],
      );

      await s.asRole(alice);

      for (const id of [granted, other]) {
        expect(
          await s.value<boolean>(
            "calendar_rows.calendar_access($1, $2, 'read')",
            [id, alice.id],
          ),
        ).toBe(
          await s.value<boolean>(`${schema}.readable($1, $2)`, [id, alice.id]),
        );
      }

      expect(
        await s.value<boolean>(
          "calendar_rows.calendar_access($1, $2, 'read')",
          [granted, alice.id],
        ),
      ).toBe(true);

      await s.asRole(bob);

      expect(
        await s.value<boolean>(
          "calendar_rows.calendar_access($1, $2, 'read')",
          [granted, alice.id],
        ),
      ).toBe(false);
      expect(
        await s.hint("calendar_rows.calendar_access_for($1, $2, 'read')", [
          granted,
          alice.id,
        ]),
      ).toMatch(/permission denied/u);
    } finally {
      await s.close();
    }
  });

  it("serves a calendar feed for its creator with nobody signed in, until the grant goes", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = `rows_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(provider(schema));
      await s.install(["organizations", "share-links", "calendar"], {
        ...layout(schema),
      });

      const owner = await s.user("owner");
      const alice = await s.user("alice");
      const org = await s.organization(owner, { admin: alice });

      const calendar = createCalendar({
        transport: sqlTransport(s.sql),
        schema: "calendar_rows",
      });

      await s.service();

      const { id } = await calendar
        .createCalendar({ organizationId: org, name: "Team" })
        .orThrow();

      await s.client.query(
        `insert into ${schema}.row_grants values ($1, $2, 'agendaCalendar.read'), ($1, $2, 'agendaCalendar.update')`,
        [alice.id, id],
      );

      await s.as(alice);
      await calendar
        .upsert({
          calendarId: id,
          input: {
            title: "Standup",
            startsAt: Temporal.Now.instant().add({ hours: 24 }),
            endsAt: Temporal.Now.instant().add({ hours: 25 }),
          },
        })
        .orThrow();

      const link = await s.value<{ token: string }>(
        "better_supabase.create_share_link($1, 'calendar', $2, 'view')",
        [org, id],
      );

      await s.asRole("anon");

      expect(await calendar.feed(link.token).orThrow()).toContain(
        "SUMMARY:Standup",
      );

      await s.service();
      await s.client.query(`insert into ${schema}.disabled values ($1)`, [
        alice.id,
      ]);
      await s.asRole("anon");

      expect(await calendar.feed(link.token).orThrow()).toBeNull();

      await s.service();
      await s.client.query(`delete from ${schema}.disabled`);
      await s.client.query(
        `delete from ${schema}.row_grants where permission = 'agendaCalendar.read'`,
      );
      await s.asRole("anon");

      expect(await calendar.feed(link.token).orThrow()).toBeNull();
    } finally {
      await s.close();
    }
  });

  it("serves a calendar feed for a creator whose access comes from a role or a team", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = `rows_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(provider(schema));
      await s.install(["organizations", "share-links", "calendar"], {
        ...layout(schema),
      });

      const owner = await s.user("owner");
      const byRole = await s.user("by-role");
      const byTeam = await s.user("by-team");

      const org = await s.organization(owner, {
        viewer: byRole,
        member: byTeam,
      });

      const calendar = createCalendar({
        transport: sqlTransport(s.sql),
        schema: "calendar_rows",
      });

      await s.service();

      const { id } = await calendar
        .createCalendar({ organizationId: org, name: "Team" })
        .orThrow();

      const team = crypto.randomUUID();
      await s.client.query(
        `insert into ${schema}.role_grants values ('viewer', $1, 'agendaCalendar.read'), ('viewer', $1, 'agendaCalendar.update')`,
        [id],
      );
      await s.client.query(
        `insert into ${schema}.team_members values ($1, $2)`,
        [team, byTeam.id],
      );
      await s.client.query(
        `insert into ${schema}.team_grants values ($1, $2, 'agendaCalendar.read'), ($1, $2, 'agendaCalendar.update')`,
        [team, id],
      );
      await calendar
        .upsert({
          calendarId: id,
          input: {
            title: "Retro",
            startsAt: Temporal.Now.instant().add({ hours: 24 }),
            endsAt: Temporal.Now.instant().add({ hours: 25 }),
          },
        })
        .orThrow();

      const tokens: string[] = [];

      for (const creator of [byRole, byTeam]) {
        await s.as(creator);

        const link = await s.value<{ token: string }>(
          "better_supabase.create_share_link($1, 'calendar', $2, 'view')",
          [org, id],
        );

        tokens.push(link.token);
        await s.asRole("anon");

        expect(await calendar.feed(link.token).orThrow()).toContain(
          "SUMMARY:Retro",
        );

        await s.service();
      }

      await s.client.query(`delete from ${schema}.role_grants`);
      await s.client.query(`delete from ${schema}.team_members`);
      await s.asRole("anon");

      for (const token of tokens) {
        expect(await calendar.feed(token).orThrow()).toBeNull();
      }
    } finally {
      await s.close();
    }
  });

  it("maps the provider's row grants to drive node roles like a hand-written function", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = `rows_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(provider(schema));
      await s.install(["organizations", "outbox", "teams", "drive"], {
        modules: {
          permissions: { model: "provider" },
          drive: {
            options: {
              roleFunctions: {
                node: {
                  rows: "file_node",
                  roles: { viewer: "fileNode.read", editor: "fileNode.update" },
                },
              },
            },
          },
        },
        accessProvider: accessProvider(schema),
      });

      const owner = await s.user("owner");
      const alice = await s.user("alice");
      const tenant = await s.organization(owner, { member: alice });

      await s.service();

      const { id } = await s.value<{ id: string }>(
        "better_supabase.drive_create_folder($1, null, 'Projects')",
        [tenant],
      );

      const roles = async () => {
        await s.asRole(alice);

        const role = await s.value<string | null>(
          "better_supabase.drive_role($1)",
          [id],
        );

        const expected = await s.value<string | null>(
          `${schema}.node_role($1, $2)`,
          [id, alice.id],
        );

        const readable = await s.value<boolean>(
          "$1::uuid in (select better_supabase.drive_readable_ids())",
          [id],
        );

        await s.service();

        return { role, expected, readable };
      };

      expect(await roles()).toEqual({
        role: null,
        expected: null,
        readable: false,
      });

      await s.client.query(
        `insert into ${schema}.row_grants values ($1, $2, 'fileNode.read')`,
        [alice.id, id],
      );

      expect(await roles()).toEqual({
        role: "viewer",
        expected: "viewer",
        readable: true,
      });

      await s.client.query(
        `insert into ${schema}.row_grants values ($1, $2, 'fileNode.update')`,
        [alice.id, id],
      );

      expect(await roles()).toEqual({
        role: "editor",
        expected: "editor",
        readable: true,
      });
    } finally {
      await s.close();
    }
  });

  it("answers can_subject and can_subject_for over a parent-derived row set", async () => {
    const s = await BlockSession.open(pool);

    try {
      const schema = `rows_${crypto.randomUUID().slice(0, 8)}`;
      await s.client.query(`
        ${provider(schema)}
        set local check_function_bodies = off;
        create or replace function ${schema}.ids_with_for(p_user uuid, permission text) returns setof uuid
          language sql stable security definer set search_path = '' as $$
            select m.organization_id from better_supabase.memberships m
            where m.user_id = p_user
              and permission = 'chat.read'
              and m.role = 'viewer'
              and not exists (select 1 from ${schema}.disabled d where d.user_id = p_user)
          $$;
        create table ${schema}.channels (
          id uuid primary key default gen_random_uuid(),
          organization_id uuid not null,
          audience text not null check (audience in ('organization', 'members', 'participants')),
          user_ids uuid[],
          team_ids uuid[]
        );
        create table ${schema}.threads (
          id uuid primary key default gen_random_uuid(),
          organization_id uuid not null,
          channel_id uuid not null references ${schema}.channels (id)
        );
        grant select on ${schema}.threads to authenticated;
        create function ${schema}.rows_thread(p_permission text, p_ids text[]) returns setof text
          language sql stable security definer set search_path = '' as $$
            select t.id::text
            from ${schema}.threads t
            join ${schema}.channels c on c.id = t.channel_id and c.organization_id = t.organization_id
            where p_permission = 'thread.read'
              and (p_ids is null or t.id::text = any (p_ids))
              and exists (
                select 1 from better_supabase.memberships m
                where m.organization_id = t.organization_id
                  and m.user_id = auth.uid()
              )
              and not exists (select 1 from ${schema}.disabled d where d.user_id = auth.uid())
              and (
                (
                  c.audience = 'organization'
                  and exists (
                    select 1 from better_supabase.memberships m
                    where m.organization_id = t.organization_id
                      and m.user_id = auth.uid()
                      and m.role = 'viewer'
                  )
                )
                or (
                  c.audience = 'members'
                  and (
                    auth.uid() = any (coalesce(c.user_ids, '{}'::uuid[]))
                    or coalesce(c.team_ids, '{}'::uuid[]) && array(
                      select tm.team_id from ${schema}.team_members tm where tm.user_id = auth.uid()
                    )
                  )
                )
                or exists (
                  select 1 from ${schema}.row_grants g
                  where g.user_id = auth.uid()
                    and g.row_id = t.id::text
                    and g.permission = 'thread.read'
                )
              )
          $$;
        grant execute on function ${schema}.rows_thread(text, text[]) to authenticated;
        create function ${schema}.rows_thread_for(p_user uuid, p_permission text) returns setof text
          language plpgsql volatile security definer set search_path = '' as $$
          declare
            v_claims text := pg_catalog.current_setting('request.jwt.claims', true);
          begin
            perform pg_catalog.set_config(
              'request.jwt.claims',
              pg_catalog.jsonb_build_object('sub', p_user::text, 'role', 'authenticated')::text,
              true
            );
            return query select r from ${schema}.rows_thread(p_permission, null) r;
            perform pg_catalog.set_config('request.jwt.claims', coalesce(v_claims, ''), true);
          end
          $$;
        revoke execute on function ${schema}.rows_thread_for(uuid, text) from public, anon, authenticated;
        set local check_function_bodies = on;
      `);

      await s.install(["organizations", "subjects"], {
        modules: { permissions: { model: "provider" } },
        subjects: {
          thread: {
            table: `${schema}.threads`,
            idType: "uuid",
            tenant: "organization_id",
            permissions: { read: { key: "thread.read", rows: "thread" } },
          },
        },
        accessProvider: accessProvider(schema),
      });

      const owner = await s.user("owner");
      const reader = await s.user("reader");
      const listed = await s.user("listed");
      const teamMember = await s.user("team-member");
      const participant = await s.user("participant");
      const outsider = await s.user("outsider");

      const org = await s.organization(owner, { viewer: reader });

      await s.service();

      await s.client.query(
        `insert into better_supabase.memberships (organization_id, user_id, role)
         values ($1, $2, 'member'), ($1, $3, 'member'), ($1, $4, 'member')`,
        [org, listed.id, teamMember.id, participant.id],
      );

      const teamId = crypto.randomUUID();
      await s.client.query(
        `insert into ${schema}.team_members (team_id, user_id) values ($1, $2)`,
        [teamId, teamMember.id],
      );

      const insertId = async (
        sql: string,
        params: readonly unknown[],
      ): Promise<string> => {
        const result = await s.client.query<{ id: string }>(sql, [...params]);
        const id = result.rows[0]?.id;

        if (!id) {
          throw new Error("Expected returning id");
        }

        return id;
      };

      const orgChannel = await insertId(
        `insert into ${schema}.channels (organization_id, audience, user_ids, team_ids)
         values ($1, 'organization', array[$2::uuid], array[$3::uuid]) returning id`,
        [org, listed.id, teamId],
      );

      const membersChannel = await insertId(
        `insert into ${schema}.channels (organization_id, audience, user_ids, team_ids)
         values ($1, 'members', array[$2::uuid], array[$3::uuid]) returning id`,
        [org, listed.id, teamId],
      );

      const privateChannel = await insertId(
        `insert into ${schema}.channels (organization_id, audience, user_ids, team_ids)
         values ($1, 'participants', array[$2::uuid], array[$3::uuid]) returning id`,
        [org, listed.id, teamId],
      );

      const orgThread = await insertId(
        `insert into ${schema}.threads (organization_id, channel_id) values ($1, $2) returning id`,
        [org, orgChannel],
      );

      const membersThread = await insertId(
        `insert into ${schema}.threads (organization_id, channel_id) values ($1, $2) returning id`,
        [org, membersChannel],
      );

      const privateThread = await insertId(
        `insert into ${schema}.threads (organization_id, channel_id) values ($1, $2) returning id`,
        [org, privateChannel],
      );

      await s.client.query(
        `insert into ${schema}.row_grants (user_id, row_id, permission) values ($1, $2, 'thread.read')`,
        [participant.id, privateThread],
      );

      const canCaller = async (
        user: TestUser,
        threadId: string,
      ): Promise<boolean> => {
        await s.asRole(user);

        return s.value<boolean>(
          "better_supabase.can_subject('thread', $1, 'read')",
          [threadId],
        );
      };

      expect(await canCaller(reader, orgThread)).toBe(true);
      expect(await canCaller(reader, membersThread)).toBe(false);
      expect(await canCaller(listed, membersThread)).toBe(true);
      expect(await canCaller(listed, orgThread)).toBe(false);
      expect(await canCaller(listed, privateThread)).toBe(false);
      expect(await canCaller(teamMember, membersThread)).toBe(true);
      expect(await canCaller(teamMember, privateThread)).toBe(false);
      expect(await canCaller(participant, privateThread)).toBe(true);
      expect(await canCaller(participant, membersThread)).toBe(false);
      expect(await canCaller(owner, orgThread)).toBe(false);
      expect(await canCaller(outsider, membersThread)).toBe(false);

      await s.service();

      expect(
        await s.value<boolean>(
          "better_supabase.can_subject_for($1, 'thread', $2, 'read')",
          [teamMember.id, membersThread],
        ),
      ).toBe(true);
      expect(
        await s.value<boolean>(
          "better_supabase.can_subject_for($1, 'thread', $2, 'read')",
          [listed.id, privateThread],
        ),
      ).toBe(false);

      // Disabling a user revokes both caller and named-user decisions immediately.
      await s.client.query(`insert into ${schema}.disabled values ($1)`, [
        teamMember.id,
      ]);

      expect(
        await s.value<boolean>(
          "better_supabase.can_subject_for($1, 'thread', $2, 'read')",
          [teamMember.id, membersThread],
        ),
      ).toBe(false);
      expect(await canCaller(teamMember, membersThread)).toBe(false);
    } finally {
      await s.close();
    }
  });
});
