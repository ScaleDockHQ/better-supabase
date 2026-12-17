import type { BlockSqlContext } from "../context.ts";
import type { ListSortKey } from "../list-template.ts";

import { sqlString } from "../../core/template.ts";
import { archiveRestoreFunctions } from "../archive-sql.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import { keysetPredicate } from "../list-template.ts";
import { loadRecord, loadRecordUnguarded } from "../record-guard.ts";
import {
  pageSize,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { asText } from "./over-app.ts";
import { postPageFunctions } from "./posts-pages.ts";
import { postsSql } from "./posts-sql.ts";

const KEY = "^[a-z0-9][a-z0-9_-]{0,62}$";

function boardFunctions(ctx: BlockSqlContext): string {
  const q = postsSql(ctx);
  const { fn, b, boards, invalid, forbidden, boardMissing, boardJson } = q;

  const description =
    "nullif(trim(upsert_post_board.board ->> 'description'), '')";

  const archived =
    "case when coalesce((upsert_post_board.board ->> 'archived')::boolean, false) then now() end";

  const inserted = (
    [
      ["tenant", "upsert_post_board.tenant"],
      ["key", "v_key"],
      ["name", "v_name"],
      ["description", description],
      ["kind", ctx.cast("boards", "kind", "v_kind")],
      ["archivedAt", archived],
      ["createdBy", "auth.uid()"],
    ] as const
  ).filter(([column]) => ctx.has("boards", column));

  const updated = [
    `${b("name")} = v_name`,
    ...(q.hasBoard("description")
      ? [
          `${b("description")} = case when upsert_post_board.board ? 'description' then ${description} else x.${b("description")} end`,
        ]
      : []),
    `${b("kind")} = ${ctx.cast("boards", "kind", "v_kind")}`,
    ...(q.hasBoard("archivedAt")
      ? [
          `${b("archivedAt")} = case when upsert_post_board.board ? 'archived' then case when (upsert_post_board.board ->> 'archived')::boolean then coalesce(x.${b("archivedAt")}, now()) end else x.${b("archivedAt")} end`,
        ]
      : []),
    ...(q.hasBoard("updatedAt") ? [`${b("updatedAt")} = now()`] : []),
  ];

  const saved = createdOrUpdated(`v_old.${b("id")} is null`, (verb) =>
    ctx.record({
      type: `post_board.${verb}`,
      payload: `jsonb_build_object('organizationId', v_row.${b("tenant")}, 'id', v_row.${b("id")}, 'key', v_row.${b("key")}, 'kind', v_row.${b("kind")})`,
      subject: `'post-boards/' || v_row.${b("id")}::text`,
      tenant: `v_row.${b("tenant")}`,
      audit: {
        category: "data",
        targetType: "post_board",
        recordId: `v_row.${b("id")}::text`,
        targetLabel: `v_row.${b("name")}`,
        summary: sqlString(`${verb} a board`),
      },
    }),
  );

  return `-- Creates or changes a board. board is { id?, key, name, description, kind,
-- archived }; keys left out keep their value, and the key can't change.
create or replace function ${fn("upsert_post_board")}(tenant ${ctx.idType}, board jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old ${boards};
  v_row ${boards};
  v_key text;
  v_name text;
  v_kind text;
begin
  if not ${q.allowed("upsert_post_board.tenant", q.manage)} then
    ${forbidden("not allowed to manage boards")}
  end if;
  if jsonb_typeof(upsert_post_board.board) is distinct from 'object' then
    ${invalid("board must be an object")}
  end if;
  v_id := nullif(upsert_post_board.board ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from ${boards} x where x.${b("id")} = v_id and x.${b("tenant")} = upsert_post_board.tenant for update;
    if v_old.${b("id")} is null then
      ${boardMissing}
    end if;
    if upsert_post_board.board ? 'key' and upsert_post_board.board ->> 'key' is distinct from v_old.${b("key")} then
      ${invalid("a board's key can't change")}
    end if;
  end if;
  v_key := coalesce(v_old.${b("key")}, upsert_post_board.board ->> 'key');
  v_name := coalesce(nullif(trim(upsert_post_board.board ->> 'name'), ''), v_old.${b("name")});
  v_kind := coalesce(upsert_post_board.board ->> 'kind', ${asText(ctx, "boards", `v_old.${b("kind")}`)}, 'forum');
  if v_key is null or v_key !~ ${sqlString(KEY)} then
    ${invalid("a board needs a key of lowercase letters, digits, dashes and underscores")}
  end if;
  if v_name is null or length(v_name) > 200 then
    ${invalid("a board needs a name of at most 200 characters")}
  end if;
  if v_kind not in ('forum', 'feedback') then
    ${invalid("a board's kind is forum or feedback")}
  end if;
  if v_old.${b("id")} is null then
    insert into ${boards} (${inserted.map(([column]) => b(column)).join(", ")})
    values (${inserted.map(([column, value], index) => `${index === 0 ? "" : column === "archivedAt" ? ",\n      " : ", "}${value}`).join("")})
    returning * into v_row;
  else
    update ${boards} x set
      ${updated.join(",\n      ")}
    where x.${b("id")} = v_old.${b("id")}
    returning * into v_row;
  end if;
  ${saved}
  return ${boardJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_post_board")}(${ctx.idType}, jsonb)`)}

-- The organization's boards by name; archived ones only when asked.
create or replace function ${fn("list_post_boards")}(tenant ${ctx.idType}, archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${boardJson("x")} order by x.${b("name")}, x.${b("id")}), '[]'::jsonb)
  from ${boards} x
  where x.${b("tenant")} = list_post_boards.tenant${q.hasBoard("archivedAt") ? `\n    and (coalesce(list_post_boards.archived, false) or x.${b("archivedAt")} is null)` : ""}
$$;
${userGrant(`${fn("list_post_boards")}(${ctx.idType}, boolean)`)}
`;
}

function postWrites(ctx: BlockSqlContext): string {
  const q = postsSql(ctx);

  const { fn, b, p, boards, posts, subject, invalid, forbidden, postMissing } =
    q;

  const namedPurge = ctx.namedKey("purge");

  const purgeKey = namedPurge === undefined ? undefined : sqlString(namedPurge);

  const track = q.moderation.fn("moderation_track");
  const banned = q.moderation.fn("moderation_banned");
  const initial = q.mode === "pre" ? "'pending'" : "'visible'";
  const touched = q.hasPost("updatedAt") ? `, ${p("updatedAt")} = now()` : "";

  const stamp = (column: string, flag: string): readonly string[] =>
    q.hasPost(column)
      ? [
          `${p(column)} = case when set_post_state.attrs ? '${flag}' then case when (set_post_state.attrs ->> '${flag}')::boolean then coalesce(x.${p(column)}, now()) end else x.${p(column)} end`,
        ]
      : [];

  const state = [
    `${p("status")} = coalesce(${ctx.cast("posts", "status", "set_post_state.attrs ->> 'status'")}, x.${p("status")})`,
    ...stamp("pinnedAt", "pinned"),
    ...stamp("lockedAt", "locked"),
    ...(q.hasPost("updatedAt") ? [`${p("updatedAt")} = now()`] : []),
  ];

  const stampChanged = ["pinnedAt", "lockedAt"]
    .filter((column) => q.hasPost(column))
    .map((column) => `v_row.${p(column)} is distinct from v_old.${p(column)}`);

  const json = (row: string): string =>
    `${q.postJson(row)} || jsonb_build_object('votes', ${q.reactions.fn("vote_tally")}(${row}.${p("tenant")}, ${subject}, ${row}.${p("id")}::text))`;

  const moderator = (row: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", `${row}.${p("tenant")}`, q.moderate)})`;

  const load = (func: string, arg: string): string =>
    loadRecord(
      `select * into v_row from ${posts} x where x.${p("id")} = ${func}.${arg} for update;`,
      postMissing,
      q.hidePost("v_row"),
    );

  return `-- A post the caller writes on a board: post is { title, body, fields }. It is
-- published at once, or held for a moderator when options.moderation is
-- "pre". Banned members can't post.
create or replace function ${fn("create_post")}(board_id uuid, post jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_me uuid := auth.uid();
  v_board ${boards};
  v_row ${posts};
  v_title text := trim(create_post.post ->> 'title');
  v_body text := coalesce(create_post.post ->> 'body', '');${q.origin.declare}
begin
  ${loadRecord(`select * into v_board from ${boards} x where x.${b("id")} = create_post.board_id;`, q.boardMissing, q.hideBoard("v_board"))}
  if not ${q.allowed(`v_board.${b("tenant")}`, q.write)} or (v_me is null and not (${SERVICE_CALLER})) then
    ${forbidden("not allowed to post on this board")}
  end if;
${
  q.hasBoard("archivedAt")
    ? `  if v_board.${b("archivedAt")} is not null then
    ${invalid("the board is archived")}
  end if;
`
    : ""
}  if ${banned}(v_board.${b("tenant")}, v_me) then
    ${forbidden("you are banned from posting in this organization")}
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    ${invalid("a post needs a title of 1 to 300 characters")}
  end if;
  if length(v_body) > ${String(q.maxBody)} then
    ${invalid(`a post's body is at most ${String(q.maxBody)} characters`)}
  end if;
${q.origin.assign({ attrs: "create_post.post", old: "v_row", changed: "false" }).slice(1)}
  insert into ${posts} (${p("tenant")}, ${p("board")}, ${p("author")}, ${p("title")}, ${p("body")}, ${p("moderation")}${q.origin.writes.map(([column]) => `, ${column}`).join("")})
  values (v_board.${b("tenant")}, v_board.${b("id")}, v_me, v_title, v_body, ${ctx.cast("posts", "moderation", initial)}${q.origin.writes.map(([, value]) => `, ${value}`).join("")})
  returning * into v_row;${writeExtraColumns(posts, q.extras, "(create_post.post -> 'fields')", `x.${p("id")} = v_row.${p("id")}`, "v_row")}
  perform ${track}(v_row.${p("tenant")}, ${subject}, v_row.${p("id")}::text, v_me, ${initial});
  ${q.record("post.created", "v_row", false)}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("create_post")}(uuid, jsonb)`)}

-- Changes a post's title, body, fields or AI origin: its author while it isn't locked, or a
-- moderator. Under pre-moderation the author's edit goes back to the queue.
create or replace function ${fn("update_post")}(post_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${posts};
  v_moderator boolean;
  v_title text;
  v_body text;${q.origin.declare}
begin
  ${load("update_post", "post_id")}
  v_moderator := ${moderator("v_row")};
  if not v_moderator and (v_row.${p("author")} is distinct from auth.uid()${q.hasPost("lockedAt") ? ` or v_row.${p("lockedAt")} is not null` : ""}) then
    ${forbidden("not allowed to change this post")}
  end if;
  if jsonb_typeof(update_post.attrs) is distinct from 'object' then
    ${invalid("attrs must be an object")}
  end if;${
    q.hasPost("archivedAt")
      ? `
  if v_row.${p("archivedAt")} is not null then
    ${invalid("the post is archived; restore it first")}
  end if;`
      : ""
  }
  v_title := case when update_post.attrs ? 'title' then trim(update_post.attrs ->> 'title') else v_row.${p("title")} end;
  v_body := case when update_post.attrs ? 'body' then coalesce(update_post.attrs ->> 'body', '') else v_row.${p("body")} end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    ${invalid("a post needs a title of 1 to 300 characters")}
  end if;
  if length(v_body) > ${String(q.maxBody)} then
    ${invalid(`a post's body is at most ${String(q.maxBody)} characters`)}
  end if;
${q.origin
  .assign({
    attrs: "update_post.attrs",
    old: "v_row",
    changed: `v_title is distinct from v_row.${p("title")} or v_body is distinct from v_row.${p("body")}`,
  })
  .slice(1)}
  update ${posts} x set ${p("title")} = v_title, ${p("body")} = v_body${q.origin.writes.map(([column, value]) => `, ${column} = ${value}`).join("")}${touched}
  where x.${p("id")} = v_row.${p("id")}
  returning * into v_row;${writeExtraColumns(posts, q.extras, "(update_post.attrs -> 'fields')", `x.${p("id")} = v_row.${p("id")}`, "v_row")}${
    q.mode === "pre"
      ? `
  if not v_moderator then
    perform ${track}(v_row.${p("tenant")}, ${subject}, v_row.${p("id")}::text, v_row.${p("author")}, 'pending');
    select * into v_row from ${posts} x where x.${p("id")} = v_row.${p("id")};
  end if;`
      : ""
  }
  ${q.record("post.updated", "v_row", false)}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("update_post")}(uuid, jsonb)`)}

-- Sets a post's status (open, under_review, planned, in_progress, done or
-- closed), pins or unpins it and locks or unlocks its replies. attrs is
-- { status?, pinned?, locked? }. Moderators only.
create or replace function ${fn("set_post_state")}(post_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${posts};
  v_old ${posts};
begin
  ${load("set_post_state", "post_id")}
  if not ${moderator("v_row")} then
    ${forbidden("not allowed to moderate posts")}
  end if;
  if jsonb_typeof(set_post_state.attrs) is distinct from 'object' then
    ${invalid("attrs must be an object")}
  end if;
  v_old := v_row;
  update ${posts} x set
    ${state.join(",\n    ")}
  where x.${p("id")} = v_row.${p("id")}
  returning * into v_row;
  if v_row.${p("status")} is distinct from v_old.${p("status")} then
    ${q.record("post.status_changed", "v_row", "changed a post's status")}
  ${
    stampChanged.length === 0
      ? "end if;"
      : `elsif ${stampChanged.join(" or ")} then
    ${q.record("post.updated", "v_row", "pinned or locked a post")}
  end if;`
  }
  return ${json("v_row")};
exception when check_violation${ctx.owns("posts") ? "" : " or invalid_text_representation"} then
  ${invalid("unknown post status")}
end;
$$;
${userGrant(`${fn("set_post_state")}(uuid, jsonb)`)}

-- Merges a duplicate into another post on the same board: the duplicate
-- closes and points at the other, and its votes move there unless the voter
-- already voted on it. Replies stay on the duplicate. Moderators only.
create or replace function ${fn("merge_posts")}(source_id uuid, target_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${posts};
  v_target ${posts};
begin
  ${load("merge_posts", "source_id")}
  select * into v_target from ${posts} x where x.${p("id")} = merge_posts.target_id for update;
  if not found or v_target.${p("board")} is distinct from v_row.${p("board")} then
    ${postMissing}
  end if;
  ${q.hidePost("v_target")}
  if not ${moderator("v_row")} then
    ${forbidden("not allowed to moderate posts")}
  end if;
  if v_target.${p("id")} = v_row.${p("id")} or v_target.${p("mergedInto")} is not null${q.hasPost("archivedAt") ? ` or v_target.${p("archivedAt")} is not null` : ""} then
    ${invalid("merge into another post that wasn't merged itself")}
  end if;
  ${mergeVotes(ctx, "v_row", "v_target")}
  update ${posts} x set ${p("mergedInto")} = v_target.${p("id")}, ${p("status")} = ${ctx.cast("posts", "status", "'closed'")}${touched}
  where x.${p("id")} = v_row.${p("id")}
  returning * into v_row;
  update ${posts} x set ${p("mergedInto")} = v_target.${p("id")}${touched}
  where x.${p("mergedInto")} = v_row.${p("id")};
  ${q.record("post.merged", "v_row", "merged a post")}
  return ${json("v_target")};
end;
$$;
${userGrant(`${fn("merge_posts")}(uuid, uuid)`)}

${
  q.hasPost("archivedAt")
    ? archiveRestoreFunctions(ctx, {
        entity: "post",
        arg: "post_id",
        rowType: posts,
        table: posts,
        id: p("id"),
        archivedAt: p("archivedAt"),
        ...(q.hasPost("updatedAt") ? { updatedAt: p("updatedAt") } : {}),
        json: json("v_row"),
        archiveNote:
          "Archives a post: it leaves list_posts and keeps its replies and votes, but takes no new votes or replies. Its author or a moderator.",
        restoreNote:
          "Brings an archived post back to list_posts. Its author or a moderator.",
        load: (name) => `${load(name, "post_id")}
  if not (${moderator("v_row")} or coalesce(v_row.${p("author")} = auth.uid(), false)) then
    ${forbidden("not allowed to change this post")}
  end if;`,
        record: (type) =>
          q.record(
            type,
            "v_row",
            `post ${type.endsWith("archived") ? "archived" : "restored"}`,
          ),
      })
    : ""
}
-- Removes a post for good, with its votes. Needs permissions.purge when the
-- app sets it; otherwise the post's author or a moderator.
create or replace function ${fn("purge_post")}(post_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${posts};
begin
  ${load("purge_post", "post_id")}
  if not ${purgeKey === undefined ? `(${moderator("v_row")} or coalesce(v_row.${p("author")} = auth.uid(), false))` : q.allowed(`v_row.${p("tenant")}`, purgeKey)} then
    ${forbidden("not allowed to purge this post")}
  end if;
  delete from ${posts} x where x.${p("id")} = v_row.${p("id")};
  ${q.record("post.purged", "v_row", "post purged")}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("purge_post")}(uuid)`)}
`;
}

/** Moves the duplicate's votes to the target, skipping voters who voted there. */
function mergeVotes(
  ctx: BlockSqlContext,
  source: string,
  target: string,
): string {
  const q = postsSql(ctx);
  const { p, subject, reactions } = q;
  const c = (column: string): string => reactions.col("reactions", column);
  const table = reactions.table("reactions");

  return `insert into ${table} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("actor")}, ${c("user")}, ${c("kind")}, ${c("emoji")}, ${c("value")})
  select r.${c("tenant")}, r.${c("subjectType")}, ${target}.${p("id")}::text, r.${c("actor")}, r.${c("user")}, r.${c("kind")}, r.${c("emoji")}, r.${c("value")}
  from ${table} r
  where r.${c("tenant")} = ${source}.${p("tenant")} and r.${c("subjectType")} = ${subject}
    and r.${c("subjectId")} = ${source}.${p("id")}::text and r.${c("kind")} = 'vote'
    and not exists (
      select 1 from ${table} t
      where t.${c("tenant")} = r.${c("tenant")} and t.${c("subjectType")} = ${subject}
        and t.${c("subjectId")} = ${target}.${p("id")}::text and t.${c("kind")} = 'vote' and t.${c("actor")} = r.${c("actor")}
    );
  delete from ${table} r
  where r.${c("tenant")} = ${source}.${p("tenant")} and r.${c("subjectType")} = ${subject}
    and r.${c("subjectId")} = ${source}.${p("id")}::text and r.${c("kind")} = 'vote';`;
}

function postReads(ctx: BlockSqlContext): string {
  const q = postsSql(ctx);

  const { fn, p, posts, subject, reactions, invalid, forbidden, postMissing } =
    q;

  const sc = (column: string): string => reactions.col("scores", column);
  const rc = (column: string): string => reactions.col("reactions", column);

  const votes = (row: string, score: string): string =>
    `jsonb_build_object('votes', jsonb_build_object('score', coalesce(${score}.${sc("score")}, 0), 'up', coalesce(${score}.${sc("up")}, 0), 'down', coalesce(${score}.${sc("down")}, 0), 'vote', coalesce((
      select r.${rc("value")} from ${reactions.table("reactions")} r
      where r.${rc("tenant")} = ${row}.${p("tenant")} and r.${rc("subjectType")} = ${subject}
        and r.${rc("subjectId")} = ${row}.${p("id")}::text and r.${rc("kind")} = 'vote'
        and r.${rc("user")} = (select auth.uid())
    ), 0)))`;

  const scoreJoin = (row: string): string =>
    `left join ${reactions.table("scores")} s on s.${sc("tenant")} = ${row}.${p("tenant")} and s.${sc("subjectType")} = ${subject} and s.${sc("subjectId")} = ${row}.${p("id")}::text`;

  // The keys of each sort of list_posts over x (the post) and s (its score),
  // in the order the list reads them, for the keyset predicate of after.
  const newest: readonly ListSortKey[] = [
    { expr: `x.${p("createdAt")}`, dir: "desc", type: "timestamptz" },
    { expr: `x.${p("id")}`, dir: "asc", type: "uuid" },
  ];

  const sortKeys: Readonly<
    Record<"active" | "new" | "top", readonly ListSortKey[]>
  > = {
    active: [
      ...(q.hasPost("pinnedAt")
        ? [
            {
              expr: `coalesce(x.${p("pinnedAt")}, '-infinity'::timestamptz)`,
              dir: "desc",
              type: "timestamptz",
            } as const,
          ]
        : []),
      ...(q.hasPost("lastActivityAt")
        ? [
            {
              expr: `x.${p("lastActivityAt")}`,
              dir: "desc",
              type: "timestamptz",
            } as const,
          ]
        : []),
      ...newest,
    ],
    new: newest,
    top: [
      { expr: `coalesce(s.${sc("score")}, 0)`, dir: "desc", type: "integer" },
      ...newest,
    ],
  };

  const cursorOf = (keys: readonly ListSortKey[]): string =>
    `jsonb_build_array(${keys.map((key) => `(${key.expr})::text`).join(", ")})`;

  const sorts = ["active", "new", "top"] as const;

  return `-- One post the caller reads, with its vote tally and the caller's vote, or
-- null.
create or replace function ${fn("get_post")}(post_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${q.postJson("x")} || ${votes("x", "s")}
  from ${posts} x
  ${scoreJoin("x")}
  where x.${p("id")} = get_post.post_id
$$;
${userGrant(`${fn("get_post")}(uuid)`)}

-- Posts the caller reads. filter is { boardId?, status?, authorId?, sort?,
-- merged?, archived?, limit?, after? }: sort active (pinned first, then the
-- latest activity; the default), new or top (most votes). Merged posts only
-- with merged true; archived posts are hidden unless archived is set (true
-- lists only the archived ones). after is the id of the last post of the
-- previous page, and the page continues strictly after it in the same sort
-- (keyset, no offset).
create or replace function ${fn("list_posts")}(tenant ${ctx.idType}, filter jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filter jsonb := coalesce(list_posts.filter, '{}'::jsonb);
  v_sort text := coalesce(v_filter ->> 'sort', 'active');
  v_cursor jsonb;
begin
  if v_sort not in ('active', 'new', 'top') then
    ${invalid("sort is active, new or top")}
  end if;
  if v_filter ? 'offset' then
    ${invalid("offset paging was removed; pass after, the id of the last post of the previous page")}
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      ${invalid("after is the id of the last post of the previous page")}
    end if;
    ${loadRecordUnguarded(
      `select case v_sort ${sorts.map((sort) => `when '${sort}' then ${cursorOf(sortKeys[sort])}`).join(" ")} end
    into v_cursor
    from ${posts} x
    ${scoreJoin("x")}
    where x.${p("tenant")} = list_posts.tenant and x.${p("id")} = (v_filter ->> 'after')::uuid;`,
      invalid("after is the id of a post of the organization"),
      "row security",
      4,
    )}
  end if;
  return (
    select coalesce(jsonb_agg(e.row order by e.n), '[]'::jsonb)
    from (
      select ${q.postJson("x")} || ${votes("x", "s")} as row,
        row_number() over (order by
${q.hasPost("pinnedAt") ? `          case when v_sort = 'active' then x.${p("pinnedAt")} end desc nulls last,\n` : ""}          case when v_sort = 'top' then coalesce(s.${sc("score")}, 0) end desc,${q.hasPost("lastActivityAt") ? `\n          case when v_sort = 'active' then x.${p("lastActivityAt")} end desc,` : ""}
          x.${p("createdAt")} desc, x.${p("id")}) as n
      from ${posts} x
      ${scoreJoin("x")}
      where x.${p("tenant")} = list_posts.tenant
        and (v_filter ->> 'boardId' is null or x.${p("board")} = (v_filter ->> 'boardId')::uuid)
        and (v_filter ->> 'status' is null or ${asText(ctx, "posts", `x.${p("status")}`)} = v_filter ->> 'status')
        and (v_filter ->> 'authorId' is null or x.${p("author")} = (v_filter ->> 'authorId')::uuid)
        and (coalesce((v_filter ->> 'merged')::boolean, false) or x.${p("mergedInto")} is null)${
          q.hasPost("archivedAt")
            ? `
        and (case when v_filter ? 'archived' then (x.${p("archivedAt")} is not null) = (v_filter ->> 'archived')::boolean else x.${p("archivedAt")} is null end)`
            : ""
        }
        and ${sorts.map((sort) => `(v_sort <> '${sort}' or ${keysetPredicate(sortKeys[sort], "v_cursor")})`).join("\n        and ")}
      order by n
      limit ${pageSize("(v_filter ->> 'limit')::integer", 50, 200)}
    ) e
  );
end;
$$;
${userGrant(`${fn("list_posts")}(${ctx.idType}, jsonb)`)}

-- Sets the caller's vote on a post they read: 1 up, -1 down, 0 clears it.
-- Returns the post's tally. A merged or archived post takes no votes.
create or replace function ${fn("vote_on_post")}(post_id uuid, value integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant ${ctx.idType};
  v_merged uuid;${q.hasPost("archivedAt") ? "\n  v_archived timestamptz;" : ""}
begin
  ${loadRecord(
    `select x.${p("tenant")}, x.${p("mergedInto")}${q.hasPost("archivedAt") ? `, x.${p("archivedAt")}` : ""} into v_tenant, v_merged${q.hasPost("archivedAt") ? ", v_archived" : ""}
  from ${posts} x where x.${p("id")} = vote_on_post.post_id and x.${p("moderation")} = 'visible';`,
    postMissing,
    `if v_merged is not null then
    ${forbidden("the post was merged; vote on the post it was merged into")}
  end if;`,
  )}
${
  q.hasPost("archivedAt")
    ? `  if v_archived is not null then
    ${forbidden("the post is archived")}
  end if;
`
    : ""
}  return ${reactions.fn("vote")}(v_tenant, ${subject}, vote_on_post.post_id::text, vote_on_post.value);
end;
$$;
${userGrant(`${fn("vote_on_post")}(uuid, integer)`)}
`;
}

/** The posts module's functions. */
export function postFunctions(ctx: BlockSqlContext): string {
  return `${boardFunctions(ctx)}${postWrites(ctx)}${postReads(ctx)}${postPageFunctions(ctx)}`;
}
