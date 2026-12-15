import type { ReactionsEvents } from "../../blocks/reactions/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { Subject } from "../subjects.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, schemaPreamble, SERVICE_CALLER, userGrant } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import {
  subjectCascades,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import { inlineSubjectReadable } from "./attachments-app.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { reactionEmojiFunction } from "./reactions-emoji.ts";

const PAYLOAD = [
  "organizationId",
  "subjectType",
  "subjectId",
  "emoji",
  "actor",
  "kind",
  "value",
] as const;

const EVENTS: BlockSqlEvents<ReactionsEvents> = {
  "reaction.added": { subject: "reactions", payload: PAYLOAD },
  "reaction.deleted": { subject: "reactions", payload: PAYLOAD },
};

const NAMES: BlockSqlNames = {
  entities: {
    reaction: { table: "reactions", singular: "reaction", primary: true },
  },
  events: EVENTS,
  hooks: ["before_react", "after_react"],
  options: ["topic"],
  tables: {
    reactions: {
      name: "reactions",
      app: {},
      lifecycle: { tenant: "tenant", user: "user", export: true },
      optional: ["createdAt"],
      typed: ["kind"],
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        actor: "actor",
        user: "user_id",
        kind: "kind",
        emoji: "emoji",
        value: "value",
        createdAt: "created_at",
      },
    },
    scores: {
      name: "reaction_scores",
      app: { writes: false },
      lifecycle: { tenant: "tenant", export: true },
      optional: ["updatedAt"],
      columns: {
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        score: "score",
        up: "up",
        down: "down",
        updatedAt: "updated_at",
      },
    },
    emoji: {
      name: "custom_emoji",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      optional: ["attachment", "createdBy", "createdAt"],
      columns: {
        id: "id",
        tenant: "tenant_id",
        shortcode: "shortcode",
        attachment: "attachment_id",
        url: "url",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

/** The `emoji` of every vote row: one vote per actor and subject. */
const VOTE = "vote";

const TOPIC = /^[a-z][a-z0-9_-]{0,30}$/;
const SHORTCODE = "^:[a-z0-9_+-]{1,32}:$";

function topicOf(ctx: BlockSqlContext): string {
  const topic = ctx.text("topic", "reactions");

  if (!TOPIC.test(topic)) {
    throw new TypeError(
      "blocks.reactions.options.topic must be a lowercase name of at most 31 characters",
    );
  }

  return topic;
}

/**
 * The module's subjects. Messages (and so comments) always join them when the
 * messaging module is installed, under the message entity's subject type, even
 * when `on` lists other types.
 */
function reactionSubjects(ctx: BlockSqlContext): readonly [string, Subject][] {
  const messages =
    ctx.installed("messaging") && ctx.of("messaging").mode !== "custom"
      ? ctx.of("messaging").table("messages").replaceAll('"', "")
      : undefined;

  return subjectsOption(ctx, ["deletedAt"], {
    always: (entry) => entry.table === messages,
  });
}

/**
 * Whether the caller sees the subject, as a `case` on the subject type. The
 * function that wraps it runs as the caller, so the subject tables' own
 * policies apply.
 */
function visibleCase(
  ctx: BlockSqlContext,
  args: { readonly type: string; readonly id: string; readonly tenant: string },
): string {
  return subjectReadable(ctx, reactionSubjects(ctx), args, { live: true });
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const reactions = ctx.table("reactions");
  const emojiTable = ctx.table("emoji");
  const scores = ctx.table("scores");
  const c = (column: string): string => ctx.col("reactions", column);
  const sc = (column: string): string => ctx.col("scores", column);
  const e = (column: string): string => ctx.col("emoji", column);
  const read = ctx.permission("read", OPERATIONS["reactions.read"]);
  const create = ctx.permission("create", OPERATIONS["reactions.create"]);
  const manage = ctx.permission("manage", OPERATIONS["reactions.manage"]);
  const topic = topicOf(ctx);
  const subjects = reactionSubjects(ctx);
  const fn = (name: string): string => ctx.fn(name);
  const visible = fn("reaction_subject_visible");

  // The policies inline the check over the row's columns (ADR 0424 and 0426),
  // qualified so a subject's own `tenant_id` can't capture the row's.
  const inlineVisible = (
    table: string,
    col: (logical: string) => string,
  ): string => {
    const q = (logical: string): string => `${table}.${col(logical)}`;

    return inlineSubjectReadable(
      ctx,
      layout,
      subjects,
      {
        type: q("subjectType"),
        id: q("subjectId"),
        tenant: q("tenant"),
        fallback: `${visible}(${q("subjectType")}, ${q("subjectId")}, ${q("tenant")})`,
      },
      { module: "reactions", guest: false, live: true, typeNotNull: true },
    );
  };

  const name = ctx.tableName("reactions").name;
  const scoresName = ctx.tableName("scores").name;
  const emojiName = ctx.tableName("emoji").name;
  const reactedAt = ctx.has("reactions", "createdAt");
  const scoredAt = ctx.has("scores", "updatedAt");
  const attaches = ctx.has("emoji", "attachment");

  const emojiColumn = (row: string, column: string): string =>
    ctx.has("emoji", column) ? `${row}.${e(column)}` : "null";

  const emojiJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${e("id")}, 'shortcode', ${row}.${e("shortcode")}, 'attachmentId', ${emojiColumn(row, "attachment")}, 'url', ${row}.${e("url")}, 'createdAt', ${emojiColumn(row, "createdAt")})`;

  const emojiWritten = (
    [
      ["tenant", "upsert_custom_emoji.tenant"],
      ["shortcode", "lower(trim(both ':' from upsert_custom_emoji.shortcode))"],
      ["attachment", "upsert_custom_emoji.attachment_id"],
      ["url", "upsert_custom_emoji.url"],
      ["createdBy", "auth.uid()"],
    ] as const
  ).filter(([column]) => ctx.has("emoji", column));

  // The app's reactions table may have no default for kind.
  const emojiKind = ctx.owns("reactions")
    ? { column: "", value: "" }
    : {
        column: `, ${c("kind")}`,
        value: `, ${ctx.cast("reactions", "kind", "'emoji'")}`,
      };

  const uniqueOverApp = (
    table: string,
    tableName: string,
    what: string,
    columns: readonly string[],
  ): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${tableName}_${what}_key`)} on ${ctx.table(table)} (${columns.map((column) => ctx.col(table, column)).join(", ")});`;

  const forbidden = fail(
    "REACTION_FORBIDDEN",
    "not allowed to react to this record",
  );

  const event = (type: string, row: string): string =>
    ctx.emit({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'emoji', ${row}.${c("emoji")}, 'actor', ${row}.${c("actor")}, 'kind', ${row}.${c("kind")}, 'value', ${row}.${c("value")})`,
      subject: `'reactions/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
    });

  const tables = ctx.manages
    ? `create table if not exists ${reactions} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("subjectType")} text not null,
  ${c("subjectId")} text not null,
  ${c("actor")} text not null,
  ${c("user")} uuid,
  ${c("kind")} text not null default 'emoji' check (${c("kind")} in ('emoji', ${sqlString(VOTE)})),
  ${c("emoji")} text not null check (length(${c("emoji")}) between 1 and 64 and ${c("emoji")} !~ '\\s'),
  -- A vote's direction; an emoji counts once.
  ${c("value")} smallint not null default 1 check (${c("value")} in (-1, 1)),${reactedAt ? `\n  ${c("createdAt")} timestamptz not null default now(),` : ""}
  check (${c("kind")} = 'emoji' and ${c("value")} = 1 or ${c("kind")} = ${sqlString(VOTE)} and ${c("emoji")} = ${sqlString(VOTE)})
);
create unique index if not exists ${sqlIdent(`${name}_actor_idx`)} on ${reactions} (${c("subjectType")}, ${c("subjectId")}, ${c("actor")}, ${c("kind")}, ${c("emoji")});
create index if not exists ${sqlIdent(`${name}_tenant_idx`)} on ${reactions} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")});
create index if not exists ${sqlIdent(`${name}_user_idx`)} on ${reactions} (${c("user")});
alter table ${reactions} enable row level security;
revoke all on ${reactions} from anon;
grant select, insert, delete on ${reactions} to authenticated;
grant all on ${reactions} to service_role;

-- Each subject's vote score (up minus down), kept by reactions_tally so lists
-- can sort by it.
create table if not exists ${scores} (
  ${sc("tenant")} ${ctx.idType} not null,
  ${sc("subjectType")} text not null,
  ${sc("subjectId")} text not null,
  ${sc("score")} integer not null default 0,
  ${sc("up")} integer not null default 0 check (${sc("up")} >= 0),
  ${sc("down")} integer not null default 0 check (${sc("down")} >= 0),${scoredAt ? `\n  ${sc("updatedAt")} timestamptz not null default now(),` : ""}
  primary key (${sc("tenant")}, ${sc("subjectType")}, ${sc("subjectId")})
);
create index if not exists ${sqlIdent(`${scoresName}_rank_idx`)} on ${scores} (${sc("tenant")}, ${sc("subjectType")}, ${sc("score")} desc);${uniqueOverApp("scores", scoresName, "subject", ["tenant", "subjectType", "subjectId"])}
alter table ${scores} enable row level security;
revoke all on ${scores} from public, anon, authenticated;
grant select on ${scores} to authenticated;
grant all on ${scores} to service_role;

create table if not exists ${emojiTable} (
  ${e("id")} uuid primary key default gen_random_uuid(),
  ${e("tenant")} ${ctx.idType} not null,
  ${e("shortcode")} text not null check (${e("shortcode")} ~ '^[a-z0-9_+-]{1,32}$'),${attaches ? `\n  ${e("attachment")} uuid,` : ""}
  ${e("url")} text check (${e("url")} ~ '^https://'),${ctx.has("emoji", "createdBy") ? `\n  ${e("createdBy")} uuid,` : ""}${ctx.has("emoji", "createdAt") ? `\n  ${e("createdAt")} timestamptz not null default now(),` : ""}
  unique (${e("tenant")}, ${e("shortcode")}),
  check (${attaches ? `${e("attachment")} is not null or ` : ""}${e("url")} is not null)
);${uniqueOverApp("emoji", emojiName, "shortcode", ["tenant", "shortcode"])}
alter table ${emojiTable} enable row level security;
revoke all on ${emojiTable} from public, anon, authenticated;
grant select on ${emojiTable} to authenticated;
grant all on ${emojiTable} to service_role;
${renderPolicy(makePolicy({ table: emojiTable, name: "custom_emoji_read", command: "select", roles: ["authenticated"], using: ctx.scope.check(e("tenant"), read) }), { target: emojiTable })}
`
    : "";

  return `${schemaPreamble(ctx)}
${tables}
-- Whether the caller sees the subject. It runs as the caller, so the subject
-- tables' policies apply. plpgsql, so a subject table a later module creates
-- (messages) binds late.
create or replace function ${visible}(subject_type text, subject_id text, tenant ${ctx.idType})
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  return ${visibleCase(ctx, { type: "reaction_subject_visible.subject_type", id: "reaction_subject_visible.subject_id", tenant: "reaction_subject_visible.tenant" })};
end;
$$;
revoke execute on function ${visible}(text, text, ${ctx.idType}) from public, anon;
grant execute on function ${visible}(text, text, ${ctx.idType}) to authenticated, service_role;

${renderPolicy(makePolicy({ table: reactions, name: sqlIdent(`${ctx.tableName("reactions").name}_read`), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(c("tenant"), read)} and ${inlineVisible(reactions, c)}` }), { target: reactions })}
${renderPolicy(
  makePolicy({
    table: reactions,
    name: sqlIdent(`${ctx.tableName("reactions").name}_insert`),
    command: "insert",
    roles: ["authenticated"],
    check: `${c("user")} = (select auth.uid())
    and ${c("actor")} = (select auth.uid())::text
    and ${ctx.scope.check(c("tenant"), create)}
    and ${inlineVisible(reactions, c)}`,
  }),
  { target: reactions },
)}
${renderPolicy(makePolicy({ table: reactions, name: sqlIdent(`${ctx.tableName("reactions").name}_delete`), command: "delete", roles: ["authenticated"], using: `${c("user")} = (select auth.uid())` }), { target: reactions })}

${
  ctx.manages
    ? `${renderPolicy(makePolicy({ table: scores, name: sqlIdent(`${scoresName}_read`), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(sc("tenant"), read)} and ${inlineVisible(scores, sc)}` }), { target: scores })}
`
    : ""
}
drop trigger if exists ${ctx.trigger("reactions_check")} on ${reactions};
drop trigger if exists ${ctx.trigger("reactions_tally")} on ${reactions};
drop trigger if exists ${ctx.trigger("reactions_changed")} on ${reactions};

-- The canonical form of an emoji reaction: NFC and the fully qualified RGI
-- sequence (Unicode emoji-test.txt), or a :shortcode:; null for anything else.
-- normalizeEmoji in better-supabase/blocks/reactions computes the same.
${reactionEmojiFunction(fn("reaction_emoji"))}
${userGrant(`${fn("reaction_emoji")}(text)`)}

-- An emoji reaction is stored in its canonical form, so the same emoji in
-- another qualification counts once. A custom emoji's :shortcode: must exist
-- in the reaction's tenant.
create or replace function ${fn("reactions_check")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.${c("kind")} = 'emoji' then
    new.${c("emoji")} := ${fn("reaction_emoji")}(new.${c("emoji")});
    if new.${c("emoji")} is null then
      ${fail("REACTION_INVALID", "emoji must be one RGI emoji or a :shortcode:", "22023")}
    end if;
  end if;
  if new.${c("emoji")} ~ ${sqlString(SHORTCODE)} and not exists (
    select 1 from ${emojiTable} x
    where x.${e("tenant")} = new.${c("tenant")} and x.${e("shortcode")} = trim(both ':' from new.${c("emoji")})
  ) then
    ${fail("REACTION_INVALID", "unknown custom emoji", "22023")}
  end if;
  return new;
end;
$$;
revoke execute on function ${fn("reactions_check")}() from public, anon, authenticated;
create trigger ${ctx.trigger("reactions_check")}
  before insert on ${reactions}
  for each row execute function ${fn("reactions_check")}();

-- Records reaction.added and reaction.deleted, then tells the tenant's topic
-- which subject changed. The payload carries ids only.
create or replace function ${fn("reactions_changed")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reactions}%rowtype;
begin
  if current_setting('better_supabase.bsb_reactions_backfill', true) = 'on' then
    return null;
  end if;
  if tg_op = 'INSERT' then
    v_row := new;
    ${event("reaction.added", "v_row")}
  else
    v_row := old;
    ${event("reaction.deleted", "v_row")}
  end if;
  ${ctx.broadcast(`${sqlString(`${topic}:`)} || v_row.${c("tenant")}::text`, "'changed'", `jsonb_build_object('subjectType', v_row.${c("subjectType")}, 'subjectId', v_row.${c("subjectId")})`)}
  return null;
end;
$$;
revoke execute on function ${fn("reactions_changed")}() from public, anon, authenticated;
create trigger ${ctx.trigger("reactions_changed")}
  after insert or delete on ${reactions}
  for each row execute function ${fn("reactions_changed")}();

-- Keeps reaction_scores in step with the vote rows; a subject without votes
-- has no row.
create or replace function ${fn("reactions_tally")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reactions}%rowtype;
  v_sign integer;
begin
  if tg_op = 'INSERT' then
    v_row := new;
    v_sign := 1;
  else
    v_row := old;
    v_sign := -1;
  end if;
  if v_row.${c("kind")} <> ${sqlString(VOTE)} then
    return null;
  end if;
  insert into ${scores} as x (${sc("tenant")}, ${sc("subjectType")}, ${sc("subjectId")}, ${sc("score")}, ${sc("up")}, ${sc("down")})
  values (v_row.${c("tenant")}, v_row.${c("subjectType")}, v_row.${c("subjectId")}, v_sign * v_row.${c("value")},
    case when v_row.${c("value")} > 0 then greatest(v_sign, 0) else 0 end,
    case when v_row.${c("value")} < 0 then greatest(v_sign, 0) else 0 end)
  on conflict (${sc("tenant")}, ${sc("subjectType")}, ${sc("subjectId")}) do update set
    ${sc("score")} = x.${sc("score")} + v_sign * v_row.${c("value")},
    ${sc("up")} = x.${sc("up")} + case when v_row.${c("value")} > 0 then v_sign else 0 end,
    ${sc("down")} = x.${sc("down")} + case when v_row.${c("value")} < 0 then v_sign else 0 end${scoredAt ? `,\n    ${sc("updatedAt")} = now()` : ""};
  delete from ${scores} x
  where x.${sc("tenant")} = v_row.${c("tenant")} and x.${sc("subjectType")} = v_row.${c("subjectType")}
    and x.${sc("subjectId")} = v_row.${c("subjectId")} and x.${sc("up")} = 0 and x.${sc("down")} = 0;
  return null;
end;
$$;
revoke execute on function ${fn("reactions_tally")}() from public, anon, authenticated;
create trigger ${ctx.trigger("reactions_tally")}
  after insert or delete on ${reactions}
  for each row execute function ${fn("reactions_tally")}();

-- One subject's reactions under the read policy: emoji, count, whether the
-- caller reacted and the first ten actors, most used first.
create or replace function ${fn("reaction_list")}(tenant ${ctx.idType}, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('emoji', g.emoji, 'count', g.n, 'reacted', g.mine, 'actors', g.actors) order by g.n desc, g.first, g.emoji), '[]'::jsonb)
  from (
    select r.${c("emoji")} as emoji, count(*)::integer as n, ${reactedAt ? `min(r.${c("createdAt")})` : "null::timestamptz"} as first,
      coalesce(bool_or(r.${c("user")} = (select auth.uid())), false) as mine,
      (array_agg(r.${c("actor")} order by r.${reactedAt ? c("createdAt") : c("actor")}))[1:10] as actors
    from ${reactions} r
    where r.${c("tenant")} = reaction_list.tenant
      and r.${c("subjectType")} = reaction_list.subject_type
      and r.${c("subjectId")} = reaction_list.subject_id
      and r.${c("kind")} = 'emoji'
    group by r.${c("emoji")}
  ) g
$$;
${userGrant(`${fn("reaction_list")}(${ctx.idType}, text, text)`)}

-- Adds (present) or removes the caller's reaction, then returns the
-- subject's reactions. It runs as the caller: the insert and delete
-- policies check the permission and that the caller sees the subject.
-- The service role passes the actor (default 'service').
create or replace function ${fn("react")}(tenant ${ctx.idType}, subject_type text, subject_id text, emoji text, present boolean default true, actor text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_actor text;
  v_user uuid;
  v_emoji text := ${fn("reaction_emoji")}(react.emoji);
begin
  if ${SERVICE_CALLER} then
    v_actor := coalesce(react.actor, 'service');
  elsif react.actor is not null then
    ${fail("REACTION_FORBIDDEN", "only the service role reacts for another actor")}
  elsif not (${ctx.can("tenant", "react.tenant", create)} and ${visible}(react.subject_type, react.subject_id, react.tenant)) then
    ${forbidden}
  else
    v_user := (select auth.uid());
    v_actor := v_user::text;
  end if;
  if v_emoji is null or length(v_emoji) > 64 then
    ${fail("REACTION_INVALID", "emoji must be one RGI emoji or a :shortcode:", "22023")}
  end if;
  ${ctx.hook("before_react", [
    [ctx.idType, "react.tenant"],
    ["text", "react.subject_type"],
    ["text", "react.subject_id"],
    ["text", "v_emoji"],
    ["boolean", "coalesce(react.present, true)"],
  ])}
  if coalesce(react.present, true) then
    insert into ${reactions} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("actor")}, ${c("user")}, ${c("emoji")}${emojiKind.column})
    values (react.tenant, react.subject_type, react.subject_id, v_actor, v_user, v_emoji${emojiKind.value})
    on conflict do nothing;
  else
    delete from ${reactions} r
    where r.${c("subjectType")} = react.subject_type
      and r.${c("subjectId")} = react.subject_id
      and r.${c("tenant")} = react.tenant
      and r.${c("actor")} = v_actor
      and r.${c("kind")} = 'emoji'
      and r.${c("emoji")} = v_emoji;
  end if;
  ${ctx.hook("after_react", [
    [ctx.idType, "react.tenant"],
    ["text", "react.subject_type"],
    ["text", "react.subject_id"],
    ["text", "v_emoji"],
    ["boolean", "coalesce(react.present, true)"],
  ])}
  return ${fn("reaction_list")}(react.tenant, react.subject_type, react.subject_id);
end;
$$;
${userGrant(`${fn("react")}(${ctx.idType}, text, text, text, boolean, text)`)}

-- One subject's vote score under the read policy, with the caller's vote
-- (1, -1 or 0).
create or replace function ${fn("vote_tally")}(tenant ${ctx.idType}, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'score', coalesce(x.${sc("score")}, 0),
    'up', coalesce(x.${sc("up")}, 0),
    'down', coalesce(x.${sc("down")}, 0),
    'vote', coalesce((
      select r.${c("value")} from ${reactions} r
      where r.${c("tenant")} = vote_tally.tenant and r.${c("subjectType")} = vote_tally.subject_type
        and r.${c("subjectId")} = vote_tally.subject_id and r.${c("kind")} = ${sqlString(VOTE)}
        and r.${c("user")} = (select auth.uid())
    ), 0)
  )
  from (select 1) one
  left join ${scores} x on x.${sc("tenant")} = vote_tally.tenant
    and x.${sc("subjectType")} = vote_tally.subject_type and x.${sc("subjectId")} = vote_tally.subject_id
$$;
${userGrant(`${fn("vote_tally")}(${ctx.idType}, text, text)`)}

-- Sets the caller's vote on a subject: 1 up, -1 down, 0 clears it. Returns
-- the subject's tally. It runs as the caller, like react; the service role
-- passes the actor (default 'service').
create or replace function ${fn("vote")}(tenant ${ctx.idType}, subject_type text, subject_id text, value integer, actor text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_actor text;
  v_user uuid;
begin
  if vote.value is null or vote.value not in (-1, 0, 1) then
    ${fail("REACTION_INVALID", "a vote is 1, -1 or 0", "22023")}
  end if;
  if ${SERVICE_CALLER} then
    v_actor := coalesce(vote.actor, 'service');
  elsif vote.actor is not null then
    ${fail("REACTION_FORBIDDEN", "only the service role votes for another actor")}
  elsif not (${ctx.can("tenant", "vote.tenant", create)} and ${visible}(vote.subject_type, vote.subject_id, vote.tenant)) then
    ${forbidden}
  else
    v_user := (select auth.uid());
    v_actor := v_user::text;
  end if;
  if exists (
    select 1 from ${reactions} r
    where r.${c("subjectType")} = vote.subject_type and r.${c("subjectId")} = vote.subject_id
      and r.${c("tenant")} = vote.tenant and r.${c("actor")} = v_actor
      and r.${c("kind")} = ${sqlString(VOTE)} and r.${c("value")} = vote.value
  ) then
    return ${fn("vote_tally")}(vote.tenant, vote.subject_type, vote.subject_id);
  end if;
  delete from ${reactions} r
  where r.${c("subjectType")} = vote.subject_type and r.${c("subjectId")} = vote.subject_id
    and r.${c("tenant")} = vote.tenant and r.${c("actor")} = v_actor and r.${c("kind")} = ${sqlString(VOTE)};
  if vote.value <> 0 then
    insert into ${reactions} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("actor")}, ${c("user")}, ${c("kind")}, ${c("emoji")}, ${c("value")})
    values (vote.tenant, vote.subject_type, vote.subject_id, v_actor, v_user, ${ctx.cast("reactions", "kind", sqlString(VOTE))}, ${sqlString(VOTE)}, vote.value);
  end if;
  return ${fn("vote_tally")}(vote.tenant, vote.subject_type, vote.subject_id);
end;
$$;
${userGrant(`${fn("vote")}(${ctx.idType}, text, text, integer, text)`)}

-- The vote tallies of many subjects of one type, as { subjectId: tally }.
create or replace function ${fn("vote_summary")}(tenant ${ctx.idType}, subject_type text, subject_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s.id, ${fn("vote_tally")}(vote_summary.tenant, vote_summary.subject_type, s.id)), '{}'::jsonb)
  from (select distinct unnest(vote_summary.subject_ids[1:200]) as id) s
$$;
${userGrant(`${fn("vote_summary")}(${ctx.idType}, text, text[])`)}

-- The reactions of many subjects of one type, as { subjectId: [...] }.
create or replace function ${fn("reaction_summary")}(tenant ${ctx.idType}, subject_type text, subject_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s.id, ${fn("reaction_list")}(reaction_summary.tenant, reaction_summary.subject_type, s.id)), '{}'::jsonb)
  from (select distinct unnest(reaction_summary.subject_ids[1:200]) as id) s
$$;
${userGrant(`${fn("reaction_summary")}(${ctx.idType}, text, text[])`)}

create or replace function ${fn("upsert_custom_emoji")}(tenant ${ctx.idType}, shortcode text, attachment_id uuid default null, url text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${emojiTable}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "upsert_custom_emoji.tenant", manage)}) then
    ${fail("REACTION_FORBIDDEN", "not allowed to manage custom emoji")}
  end if;
  insert into ${emojiTable} (${emojiWritten.map(([column]) => e(column)).join(", ")})
  values (${emojiWritten.map(([, value]) => value).join(", ")})
  on conflict (${e("tenant")}, ${e("shortcode")}) do update
    set ${attaches ? `${e("attachment")} = excluded.${e("attachment")}, ` : ""}${e("url")} = excluded.${e("url")}
  returning * into v_row;
  return ${emojiJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_custom_emoji")}(${ctx.idType}, text, uuid, text)`)}

-- Deletes a custom emoji and the reactions that used it.
create or replace function ${fn("delete_custom_emoji")}(emoji_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${emojiTable}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${emojiTable} x where x.${e("id")} = delete_custom_emoji.emoji_id;`,
    `return false;`,
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${e("tenant")}`,
      read,
      write: manage,
      missing: "return false;",
      forbidden: fail(
        "REACTION_FORBIDDEN",
        "not allowed to manage custom emoji",
      ),
      service: SERVICE_CALLER,
    }),
  )}
  delete from ${reactions} r
    where r.${c("tenant")} = v_row.${e("tenant")} and r.${c("emoji")} = ':' || v_row.${e("shortcode")} || ':';
  delete from ${emojiTable} x where x.${e("id")} = v_row.${e("id")};
  return true;
end;
$$;
${userGrant(`${fn("delete_custom_emoji")}(uuid)`)}

create or replace function ${fn("list_custom_emoji")}(tenant ${ctx.idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${emojiJson("x")} order by x.${e("shortcode")}), '[]'::jsonb)
  from ${emojiTable} x
  where x.${e("tenant")} = list_custom_emoji.tenant
$$;
${userGrant(`${fn("list_custom_emoji")}(${ctx.idType})`)}

-- Members join ${topic}:{tenant}; payloads name the subject that changed.
do $do$
begin
  if to_regclass('realtime.messages') is not null then
        ${renderPolicy(
          makePolicy({
            table: "realtime.messages",
            name: ctx.trigger("reactions_receive"),
            command: "select",
            roles: ["authenticated"],
            using: `realtime.messages.extension = 'broadcast'
        and (select realtime.topic()) like ${sqlString(`${topic}:%`)}
        and substr((select realtime.topic()), ${String(topic.length + 2)}) in (select x::text from ${ctx.scope.ids(read)} x)`,
          }),
          { target: "realtime.messages" },
        )}
  end if;
end;
$do$;
${subjectCascades(ctx, subjects, (tenantAnd) => `delete from ${reactions} r where r.${c("subjectType")} = v_type and r.${c("subjectId")} = v_id${ctx.has("reactions", "tenant") ? tenantAnd("r", c("tenant")) : ""};`, { tenant: ctx.has("reactions", "tenant") })}${subjectMergeHandler(ctx, subjects, moveSubjectRows({ table: reactions, type: c("subjectType"), id: c("subjectId"), unique: [c("actor"), c("emoji")] }, "v_type"))}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "react",
      args: ["{id}", "text", "text", "text", "boolean", "text"],
      returns: "jsonb",
    },
    {
      name: "reaction_summary",
      args: ["{id}", "text", "text[]"],
      returns: "jsonb",
    },
    {
      name: "vote",
      args: ["{id}", "text", "text", "integer", "text"],
      returns: "jsonb",
    },
    {
      name: "vote_summary",
      args: ["{id}", "text", "text[]"],
      returns: "jsonb",
    },
  ];
}

/** The upgrade step from version 2: stored emoji in canonical form, merged. */
function reactionEmojiUpgradeSql(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const t = ctx.table("reactions");
  const c = (column: string): string => ctx.col("reactions", column);

  const canonical = (value: string): string =>
    `${ctx.fn("reaction_emoji")}(${value})`;

  return `${reactionEmojiFunction(ctx.fn("reaction_emoji"))}
delete from ${t} r using (
  select x.${c("id")} as id, row_number() over (
    partition by x.${c("subjectType")}, x.${c("subjectId")}, x.${c("actor")}, ${canonical(`x.${c("emoji")}`)}
    order by (x.${c("emoji")} = ${canonical(`x.${c("emoji")}`)}) desc, x.${c("id")}
  ) as position
  from ${t} x
  where x.${c("kind")} = 'emoji' and ${canonical(`x.${c("emoji")}`)} is not null
) d
where r.${c("id")} = d.id and d.position > 1;
update ${t} x set ${c("emoji")} = ${canonical(`x.${c("emoji")}`)}
where x.${c("kind")} = 'emoji' and ${canonical(`x.${c("emoji")}`)} is not null
  and ${canonical(`x.${c("emoji")}`)} <> x.${c("emoji")};`;
}

export const REACTIONS: BlockSqlDefinition = {
  internal: ["reaction_subject_visible"],
  name: "reactions",
  scopes: ["tenant"],
  title: "Reactions",
  description:
    "Emoji reactions and up or down votes on any subject and on messages, with per-tenant custom emoji, counts and a vote score per subject under the subject's own read rules and a realtime topic per tenant.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "messaging"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  upgrades: [
    {
      from: 2,
      description:
        "Emoji reactions are stored in NFC and their fully qualified RGI form, and react() and inserts refuse anything else but a :shortcode:. The step rewrites stored reactions and keeps one of each actor's reactions that become the same emoji; a stored value that is neither stays as it is.",
      sql: reactionEmojiUpgradeSql,
    },
  ],
  names: NAMES,
  topics: (ctx) => [`${topicOf(ctx)}:{tenant}`],
  contract,
  build,
};
