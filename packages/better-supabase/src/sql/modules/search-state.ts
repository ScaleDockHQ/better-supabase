import type { BlockSqlContext } from "../context.ts";
import type { UserState } from "./share-links-state.ts";

import { sqlString } from "../../core/template.ts";
import { fail, userGrant } from "../shared.ts";

export interface StateNames {
  readonly table: string;
  readonly col: (column: string) => string;
  /** The share-links state of one subject type, `options.stateSubjectType`. */
  readonly fixed?: UserState | undefined;
}

/** Recents and favorites over the share-links block's per-user state. */
export function userStateFunctions(
  ctx: BlockSqlContext,
  state: StateNames | undefined,
): string {
  const subjects = ctx.of("subjects");
  const canSubjects = subjects.fn("can_subjects");
  const title = subjects.fn("subject_title");
  const url = subjects.fn("subject_url");
  const fn = (name: string): string => ctx.fn(name);

  const rows = state
    ? `select ${state.fixed === undefined ? `s.${state.col("subjectType")}, s.${state.col("subjectId")}` : `${state.fixed.typeOf("s")}, ${state.fixed.idOf("s")}`}, s.${state.col("starredAt")}, s.${state.col("lastOpenedAt")}
  from ${state.table} s
  where s.${state.col("user")} = auth.uid()`
    : "select null::text, null::text, null::timestamptz, null::timestamptz where false";

  const upsert = (set: "opened" | "starred"): string => {
    if (!state) {
      return "return false;";
    }

    if (state.fixed !== undefined) {
      const call = set === "opened" ? "search_touch" : "search_star";

      return `${state.fixed.upsert({
        type: `${call}.subject_type`,
        id: `${call}.subject_id`,
        values:
          set === "opened"
            ? { lastOpenedAt: "now()" }
            : { starredAt: "case when search_star.starred then now() end" },
        update:
          set === "opened"
            ? `${state.col("lastOpenedAt")} = now()`
            : `${state.col("starredAt")} = case when search_star.starred then coalesce(st.${state.col("starredAt")}, now()) end`,
      })}
  return ${call}.subject_type = ${sqlString(state.fixed.fixedType ?? "")};`;
    }

    const keys = `${state.col("subjectType")}, ${state.col("subjectId")}, ${state.col("user")}`;

    const value =
      set === "opened"
        ? `${state.col("lastOpenedAt")}) values (search_touch.subject_type, search_touch.subject_id, auth.uid(), now())
  on conflict (${keys}) do update set ${state.col("lastOpenedAt")} = now();`
        : `${state.col("starredAt")}) values (search_star.subject_type, search_star.subject_id, auth.uid(), case when search_star.starred then now() end)
  on conflict (${keys}) do update set ${state.col("starredAt")} = case when search_star.starred then coalesce(st.${state.col("starredAt")}, now()) end;`;

    return `insert into ${state.table} as st (${keys}, ${value}
  return true;`;
  };

  const list = (
    name: "search_recents" | "search_favorites",
    at: "opened_at" | "starred_at",
  ): string => `
create or replace function ${fn(name)}(max_results integer default 10, types text[] default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with s as materialized (
    select s.subject_type, s.subject_id, s.opened_at, s.starred_at, s.${at} as at
    from ${fn("search_user_state")}() s
    where s.${at} is not null
      and (${name}.types is null or s.subject_type = any (${name}.types))
  ),
  ok as materialized (
    select t.subject_type, r.id
    from (select distinct s.subject_type from s) t
    cross join lateral ${canSubjects}(t.subject_type, array(select y.subject_id from s y where y.subject_type = t.subject_type), 'read') r(id)
  )
  select coalesce(jsonb_agg(x.item order by x.at desc), '[]'::jsonb)
  from (
    select s.at, jsonb_build_object(
      'subjectType', s.subject_type,
      'subjectId', s.subject_id,
      'title', ${title}(s.subject_type, s.subject_id),
      'url', ${url}(s.subject_type, s.subject_id),
      'openedAt', s.opened_at,
      'starredAt', s.starred_at
    ) as item
    from s
    join ok on ok.subject_type = s.subject_type and ok.id = s.subject_id
    order by s.at desc
    limit least(greatest(coalesce(${name}.max_results, 10), 1), 100)
  ) x
$$;
${userGrant(`${fn(name)}(integer, text[])`)}`;

  return `
-- The caller's own rows of the share-links per-user state. The lists below
-- run as the caller, so can_subjects sees what they can read.
create or replace function ${fn("search_user_state")}()
returns table (subject_type text, subject_id text, starred_at timestamptz, opened_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  ${rows}
$$;
${userGrant(`${fn("search_user_state")}()`)}
${list("search_recents", "opened_at")}
${list("search_favorites", "starred_at")}

create or replace function ${fn("search_touch")}(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if auth.uid() is null then
    ${fail("SEARCH_SIGNED_OUT", "sign in to keep recents")}
  end if;
  ${upsert("opened")}
end;
$$;
${userGrant(`${fn("search_touch")}(text, text)`)}

create or replace function ${fn("search_star")}(subject_type text, subject_id text, starred boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if auth.uid() is null then
    ${fail("SEARCH_SIGNED_OUT", "sign in to keep favorites")}
  end if;
  ${upsert("starred")}
end;
$$;
${userGrant(`${fn("search_star")}(text, text, boolean)`)}`;
}
