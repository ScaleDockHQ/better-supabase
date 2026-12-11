import type { BlockSqlContext } from "../context.ts";
import type { NotifyNames } from "./notifications-sql.ts";

import { sqlString } from "../../core/template.ts";
import { pageSize } from "../shared.ts";
import { itemJson } from "./notifications-items.ts";

export const INBOX_MAX_ITEMS = 500;

function names(n: NotifyNames) {
  const e = (logical: string) => n.col("events", logical);
  const r = (logical: string) => n.col("recipients", logical);
  const resolved = n.has("recipients", "resolvedAt");
  const subjectType = n.has("events", "subjectType");
  const subjects = subjectType && n.has("events", "subjectId");

  return { e, r, resolved, subjectType, subjects };
}

/**
 * One order of the page: its `order by`, and the condition that keeps the rows
 * after the cursor row ($9 created at, $10 id). An order by a key (type,
 * subject, status) compares the key with the cursor row's, read by its id, then
 * breaks ties newest first.
 */
interface PageOrder {
  readonly name: string;
  readonly sql: string;
  readonly after: string;
}

function orders(n: NotifyNames): readonly PageOrder[] {
  const { e, r, resolved } = names(n);

  const statusRank = (rc: string): string =>
    resolved
      ? `case when ${rc}.${r("resolvedAt")} is not null then 2 when ${rc}.${r("readAt")} is null then 0 else 1 end`
      : `case when ${rc}.${r("readAt")} is null then 0 else 1 end`;

  const newest = `rc.${r("createdAt")} desc, rc.${r("id")} desc`;
  const older = `(rc.${r("createdAt")}, rc.${r("id")}) < ($9, $10)`;

  // The cursor row's key: the same expression over the caller's row $10.
  const cursorKey = (key: (rc: string, ev: string) => string): string =>
    `(select ${key("cr", "ce")} from ${n.table("recipients")} cr join ${n.table("events")} ce on ce.${e("id")} = cr.${r("event")} where cr.${r("id")} = $10 and cr.${r("user")} = $1)`;

  const keyed = (
    name: string,
    key: (rc: string, ev: string) => string,
    collate: string,
    descending: boolean,
  ): PageOrder => {
    const own = `${key("rc", "ev")}${collate}`;
    const cursor = `${cursorKey(key)}${collate}`;

    return {
      name,
      sql: `${own}${descending ? " desc" : ""}, ${newest}`,
      after: `(${own} ${descending ? "<" : ">"} ${cursor} or (${own} = ${cursor} and ${older}))`,
    };
  };

  const type = (_rc: string, ev: string): string => `${ev}.${e("type")}`;

  const subject = (_rc: string, ev: string): string =>
    `lower(coalesce(${ev}.${e("subjectLabel")}, ''))`;

  const status = (rc: string): string => statusRank(rc);
  const plain = { sql: newest, after: older };
  const C = ' collate "C"';

  return [
    { name: "newest", ...plain },
    {
      name: "oldest",
      sql: `rc.${r("createdAt")}, rc.${r("id")}`,
      after: `(rc.${r("createdAt")}, rc.${r("id")}) > ($9, $10)`,
    },
    keyed("type", type, C, false),
    keyed("type_desc", type, C, true),
    ...(n.has("events", "subjectLabel")
      ? [
          keyed("subject", subject, C, false),
          keyed("subject_desc", subject, C, true),
        ]
      : [
          { name: "subject", ...plain },
          { name: "subject_desc", ...plain },
        ]),
    keyed("status", status, "", false),
    keyed("status_desc", status, "", true),
  ];
}

export function pageFilters(n: NotifyNames): string {
  const { e, r, resolved, subjectType, subjects } = names(n);
  const fn = "notification_page";

  const flag = (key: string, column: string) =>
    `case (g ->> '${key}')::boolean when true then 'rc.${column} is not null' when false then 'rc.${column} is null' end`;

  const list = (key: string, sql: string) =>
    `case when g ? '${key}' then format(${sqlString(sql)}, array(select jsonb_array_elements_text(g -> '${key}'))) end`;

  const groups = [
    list("types", `ev.${e("type")} = any(%L::text[])`),
    list("exclude_types", `ev.${e("type")} <> all(%L::text[])`),
    ...(subjectType
      ? [list("subject_types", `ev.${e("subjectType")} = any(%L::text[])`)]
      : []),
    flag("read", r("readAt")),
    ...(resolved ? [flag("resolved", r("resolvedAt"))] : []),
  ];

  return `
  if ${fn}.exclude_types is not null then
    v_where := v_where || $q$ and ev.${e("type")} <> all($11)$q$;
  end if;${
    subjects
      ? `
  if ${fn}.subject_ids is not null then
    v_where := v_where || $q$ and ev.${e("subjectId")} = any($12)$q$;
  end if;`
      : ""
  }
  if ${fn}.any_of is not null then
    if jsonb_typeof(${fn}.any_of) <> 'array'
      or exists (select 1 from jsonb_array_elements(${fn}.any_of) g where jsonb_typeof(g) <> 'object') then
      raise exception 'any_of is an array of filter objects' using errcode = '22023';
    end if;
    select coalesce(string_agg('(' || concat_ws(' and ', 'true', ${groups.join(", ")}) || ')', ' or '), 'false')
    into v_any
    from jsonb_array_elements(${fn}.any_of) g;
    v_where := v_where || ' and (' || v_any || ')';
  end if;`;
}

export function notificationPage(
  ctx: BlockSqlContext,
  n: NotifyNames,
  parts: { readonly where: string; readonly search: string },
): string {
  const { e, r } = names(n);
  const id = ctx.idType;
  const list = orders(n);

  return `create or replace function ${ctx.fn("notification_page")}(
  tenant ${id} default null,
  status text default 'all',
  types text[] default null,
  subject_types text[] default null,
  search text default null,
  max_items integer default 50,
  read boolean default null,
  resolved boolean default null,
  dismissed boolean default false,
  before timestamptz default null,
  before_id uuid default null,
  total_cap integer default 10000,
  exclude_types text[] default null,
  subject_ids text[] default null,
  any_of jsonb default null,
  order_by text default 'newest'
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_where text;
  v_total_where text;
  v_any text;
  v_limit integer := ${pageSize("notification_page.max_items", 50, INBOX_MAX_ITEMS)};
  v_order text;
  v_items jsonb;
  v_total bigint;
  v_args_cap integer := notification_page.total_cap;
begin
  v_order := case coalesce(notification_page.order_by, 'newest')
${list.map((order) => `    when ${sqlString(order.name)} then ${sqlString(order.sql)}`).join("\n")}
  end;
  if v_order is null then
    raise exception 'order_by is one of ${list.map((order) => order.name).join(", ")}, not %', notification_page.order_by using errcode = '22023';
  end if;
  if notification_page.before is not null and notification_page.before_id is null and coalesce(notification_page.order_by, 'newest') not in ('newest', 'oldest') then
    raise exception 'order % continues from the last item (its createdAt and id), not an instant', notification_page.order_by using errcode = '22023';
  end if;
${parts.where}
  -- The total counts every match, also the rows before the cursor.
  v_total_where := v_where;
  -- The page continues after the cursor row in its own order, by key, so it
  -- never reads the rows before it.
  if notification_page.before is not null then
    v_where := v_where || ' and ' || case coalesce(notification_page.order_by, 'newest')
${list.map((order) => `      when ${sqlString(order.name)} then ${sqlString(order.after)}`).join("\n")}
    end;
  end if;
  -- One row more than the page says whether another page exists, and the
  -- total stops counting at total_cap (null counts every row), so a large
  -- inbox never counts all of it.
  execute $q$select coalesce(jsonb_agg(p.item order by p.n), '[]')
  from (
    select row_number() over () as n, q.item
    from (
      select ${itemJson(n)} as item
      from ${n.table("recipients")} rc
      join ${n.table("events")} ev on ev.${e("id")} = rc.${r("event")}
      where $q$ || v_where || $q$
      order by $q$ || v_order || $q$
      limit $13 + 1
    ) q
  ) p$q$
  into v_items
  using auth.uid(), notification_page.tenant, notification_page.types, notification_page.subject_types,
    ${parts.search}, notification_page.read, notification_page.resolved, notification_page.dismissed,
    notification_page.before, coalesce(notification_page.before_id, '00000000-0000-0000-0000-000000000000'::uuid),
    notification_page.exclude_types, notification_page.subject_ids, v_limit;
  execute $q$select count(*) from (
    select 1 from ${n.table("recipients")} rc
    join ${n.table("events")} ev on ev.${e("id")} = rc.${r("event")}
    where $q$ || v_total_where || case when v_args_cap is null then '' else format(' limit %s', greatest(v_args_cap, 1)) end || $q$
  ) c$q$
  into v_total
  using auth.uid(), notification_page.tenant, notification_page.types, notification_page.subject_types,
    ${parts.search}, notification_page.read, notification_page.resolved, notification_page.dismissed,
    notification_page.before, coalesce(notification_page.before_id, '00000000-0000-0000-0000-000000000000'::uuid),
    notification_page.exclude_types, notification_page.subject_ids;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(x.value order by x.ordinality) from jsonb_array_elements(v_items) with ordinality x(value, ordinality) where x.ordinality <= v_limit), '[]'),
    'hasMore', jsonb_array_length(v_items) > v_limit,
    'limit', v_limit,
    'total', v_total,
    'totalCapped', v_args_cap is not null and v_total >= v_args_cap
  );
end;
$$;
`;
}
