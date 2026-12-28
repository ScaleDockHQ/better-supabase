SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.search (
  q           text,
  types       text[]  DEFAULT NULL::text[],
  tenant      uuid    DEFAULT NULL::uuid,
  max_results integer DEFAULT 20
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_q text := btrim(coalesce(search.q, ''));
  v_norm text;
  v_web tsquery;
  v_prefix tsquery;
  v_limit integer := least(greatest(coalesce(search.max_results, 20), 1), 100);
  v_pool integer;
begin
  if length(v_q) > 256 then
    raise exception 'a search query is at most 256 characters' using errcode = '22023', hint = 'SEARCH_QUERY_TOO_LONG';
  end if;
  if v_q = '' then
    return '[]'::jsonb;
  end if;
  v_pool := v_limit * 5;
  v_norm := "better_supabase"."search_normalize"(v_q);
  v_web := websearch_to_tsquery('simple', v_norm);
  select to_tsquery('simple', string_agg(quote_literal(w) || ':*', ' & '))
    into v_prefix
    from regexp_split_to_table(v_norm, '[^[:alnum:]]+') w
    where w <> '';
  return coalesce((
    with text_hits as materialized (
      select h.subject_type, h.subject_id, h.score,
        row_number() over (order by h.score desc) as rank
      from (
        select d."subject_type" as subject_type, d."subject_id" as subject_id,
          (case
            when d."title_search" = v_norm then 3
            when starts_with(d."title_search", v_norm) then 2
            when (d."tsv" @@ v_web or (v_prefix is not null and d."tsv" @@ v_prefix)) then 1
            else 0
          end + r.base / (1 + r.base)) as score
        from "better_supabase"."search_documents" d
        cross join lateral (
          select case when d."tsv" @@ v_web or (v_prefix is not null and d."tsv" @@ v_prefix)
            then 2 * coalesce(ts_rank_cd(d."tsv", v_web), 0)
              + coalesce(ts_rank_cd(d."tsv", v_prefix), 0)
            else 0
          end + extensions.similarity(d."title_search", v_norm)::double precision as base
        ) r
        where (search.types is null or d."subject_type" = any (search.types))
          and (search.tenant is null or d."tenant_id" = search.tenant)
          and (d."tsv" @@ v_web
            or (v_prefix is not null and d."tsv" @@ v_prefix)
            or d."title_search" operator(extensions.%) v_norm)
        order by score desc
        limit v_pool
      ) h
    ),
    fused as materialized (
      select t.subject_type, t.subject_id, t.score from text_hits t
    ),
    ok as materialized (
      select t.subject_type, r.id as subject_id
      from (select distinct x.subject_type from fused x) t
      cross join lateral "better_supabase"."can_subjects"(t.subject_type, array(select y.subject_id from fused y where y.subject_type = t.subject_type), 'read') r(id)
    ),
    visible as (
      select d."tenant_id" as tenant, d."subject_type" as subject_type, d."subject_id" as subject_id,
        d."title" as title, d."url" as url, d."body" as body, f.score
      from fused f
      join ok on ok.subject_type = f.subject_type and ok.subject_id = f.subject_id
      join "better_supabase"."search_documents" d on d."subject_type" = f.subject_type and d."subject_id" = f.subject_id
      order by f.score desc, f.subject_type, f.subject_id
      limit v_limit
    )
    select jsonb_agg(jsonb_build_object(
      'organizationId', v.tenant,
      'subjectType', v.subject_type,
      'subjectId', v.subject_id,
      'title', v.title,
      'url', v.url,
      'snippet', case when v.body is null then null
        else ts_headline('simple', v.body, coalesce(v_prefix, v_web), 'StartSel="", StopSel="", MaxWords=20, MinWords=8, MaxFragments=1')
      end,
      'score', round(v.score::numeric, 6)
    ) order by v.score desc, v.subject_type, v.subject_id)
    from visible v
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.search_favorites (
  max_results integer DEFAULT 10,
  types       text[]  DEFAULT NULL::text[]
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with s as materialized (
    select s.subject_type, s.subject_id, s.opened_at, s.starred_at, s.starred_at as at
    from "better_supabase"."search_user_state"() s
    where s.starred_at is not null
      and (search_favorites.types is null or s.subject_type = any (search_favorites.types))
  ),
  ok as materialized (
    select t.subject_type, r.id
    from (select distinct s.subject_type from s) t
    cross join lateral "better_supabase"."can_subjects"(t.subject_type, array(select y.subject_id from s y where y.subject_type = t.subject_type), 'read') r(id)
  )
  select coalesce(jsonb_agg(x.item order by x.at desc), '[]'::jsonb)
  from (
    select s.at, jsonb_build_object(
      'subjectType', s.subject_type,
      'subjectId', s.subject_id,
      'title', "better_supabase"."subject_title"(s.subject_type, s.subject_id),
      'url', "better_supabase"."subject_url"(s.subject_type, s.subject_id),
      'openedAt', s.opened_at,
      'starredAt', s.starred_at
    ) as item
    from s
    join ok on ok.subject_type = s.subject_type and ok.id = s.subject_id
    order by s.at desc
    limit least(greatest(coalesce(search_favorites.max_results, 10), 1), 100)
  ) x
$function$;

CREATE OR REPLACE FUNCTION better_supabase.search_page (
  q         text    DEFAULT NULL::text,
  types     text[]  DEFAULT NULL::text[],
  tenant    uuid    DEFAULT NULL::uuid,
  filter    jsonb   DEFAULT NULL::jsonb,
  after     text    DEFAULT NULL::text,
  page_size integer DEFAULT 20
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_q text := btrim(coalesce(search_page.q, ''));
  v_mode text := 'b';
  v_norm text;
  v_hash text;
  v_web tsquery;
  v_prefix tsquery;
  v_size integer := least(greatest(coalesce(search_page.page_size, 20), 1), 100);
  v_filter jsonb := coalesce(search_page.filter, '{}'::jsonb);
  v_cur jsonb;
  v_items jsonb;
  v_more boolean;
  v_last jsonb;
  v_next text;
  v_batch integer := greatest((v_size + 1) * 2, 50);
  v_k text;
  v_i text;
  v_t text;
  v_rows jsonb;
  v_found jsonb;
  v_scanned integer;
  v_tail jsonb;
begin
  if length(v_q) > 256 then
    raise exception 'a search query is at most 256 characters' using errcode = '22023', hint = 'SEARCH_QUERY_TOO_LONG';
  end if;
  if jsonb_typeof(v_filter) is distinct from 'object' then
    raise exception 'filter must be a JSON object of facet values' using errcode = '22023', hint = 'SEARCH_FILTER_INVALID';
  end if;
  if v_q <> '' then
    v_mode := 's';
    v_norm := "better_supabase"."search_normalize"(v_q);
    v_hash := md5(v_norm);
    v_web := websearch_to_tsquery('simple', v_norm);
    select to_tsquery('simple', string_agg(quote_literal(w) || ':*', ' & '))
      into v_prefix
      from regexp_split_to_table(v_norm, '[^[:alnum:]]+') w
      where w <> '';
  end if;
  if search_page.after is not null then
    begin
      v_cur := convert_from(decode(rpad(translate(search_page.after, '-_', '+/'), length(search_page.after) + (4 - length(search_page.after) % 4) % 4, '='), 'base64'), 'UTF8')::jsonb;
    exception when others then
      v_cur := null;
    end;
    if v_cur is null or jsonb_typeof(v_cur) is distinct from 'object'
      or v_cur ->> 'm' is distinct from v_mode
      or (v_mode = 's' and v_cur ->> 'h' is distinct from v_hash) then
      raise exception 'this cursor does not belong to this query' using errcode = '22023', hint = 'SEARCH_CURSOR_INVALID';
    end if;
  end if;
  if v_mode = 'b' then
    -- Keyset batches of candidates, each checked in one can_subjects call per
    -- type, until the page and one more row are readable.
    v_k := v_cur ->> 'k';
    v_i := v_cur ->> 'i';
    v_t := v_cur ->> 't';
    v_rows := '[]'::jsonb;
    loop
      with cand as materialized (
        select d."tenant_id" as tenant, d."subject_type" as subject_type, d."subject_id" as subject_id,
          d."title" as title, d."url" as url, d."body" as body, d."facets" as facets, d."sort_key" as sort_key, null::numeric as score
        from "better_supabase"."search_documents" d
        where (search_page.types is null or d."subject_type" = any (search_page.types))
          and (search_page.tenant is null or d."tenant_id" = search_page.tenant)
          and d."facets" @> v_filter
          and (v_k is null or (d."sort_key", d."subject_id", d."subject_type") > (v_k, v_i, v_t))
        order by d."sort_key", d."subject_id", d."subject_type"
        limit v_batch
      ),
      ok as materialized (
        select t.subject_type, r.id
      from (select distinct x.subject_type from cand x) t
      cross join lateral "better_supabase"."can_subjects"(t.subject_type, array(select y.subject_id from cand y where y.subject_type = t.subject_type), 'read') r(id)
      )
      select
        coalesce(jsonb_agg(to_jsonb(x) order by x.sort_key, x.subject_id, x.subject_type) filter (where ok.id is not null), '[]'::jsonb),
        count(*),
        (array_agg(jsonb_build_array(x.sort_key, x.subject_id, x.subject_type) order by x.sort_key desc, x.subject_id desc, x.subject_type desc))[1]
      into v_found, v_scanned, v_tail
      from cand x
      left join ok on ok.subject_type = x.subject_type and ok.id = x.subject_id;
      v_rows := v_rows || v_found;
      exit when v_scanned < v_batch or jsonb_array_length(v_rows) > v_size;
      v_k := v_tail ->> 0;
      v_i := v_tail ->> 1;
      v_t := v_tail ->> 2;
    end loop;
    with lim as (
      select r.* from jsonb_to_recordset(v_rows) as r(tenant uuid, subject_type text, subject_id text, title text, url text, body text, facets jsonb, sort_key text, score numeric)
      order by r.sort_key, r.subject_id, r.subject_type
      limit v_size + 1
    ),
    page as (
      select l.*, row_number() over (order by l.sort_key, l.subject_id, l.subject_type) as rn from lim l
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'organizationId', p.tenant,
        'subjectType', p.subject_type,
        'subjectId', p.subject_id,
        'title', p.title,
        'url', p.url,
        'snippet', null,
        'score', case when p.score is null then null else round(p.score, 6) end,
        'facets', p.facets
      ) order by p.rn) filter (where p.rn <= v_size), '[]'::jsonb),
      count(*) > v_size,
      (select jsonb_build_object('m', v_mode, 'h', v_hash, 'k', l.sort_key, 'i', l.subject_id, 't', l.subject_type, 's', l.score)
        from page l where l.rn = v_size)
    into v_items, v_more, v_last
    from page p;
  else
    with pool as materialized (
      select d."subject_type" as subject_type, d."subject_id" as subject_id,
        round((case
            when d."title_search" = v_norm then 3
            when starts_with(d."title_search", v_norm) then 2
            when (d."tsv" @@ v_web or (v_prefix is not null and d."tsv" @@ v_prefix)) then 1
            else 0
          end + r.base / (1 + r.base))::numeric, 6) as score
      from "better_supabase"."search_documents" d
      cross join lateral (
          select case when d."tsv" @@ v_web or (v_prefix is not null and d."tsv" @@ v_prefix)
            then 2 * coalesce(ts_rank_cd(d."tsv", v_web), 0)
              + coalesce(ts_rank_cd(d."tsv", v_prefix), 0)
            else 0
          end + extensions.similarity(d."title_search", v_norm)::double precision as base
        ) r
      where (search_page.types is null or d."subject_type" = any (search_page.types))
          and (search_page.tenant is null or d."tenant_id" = search_page.tenant)
          and d."facets" @> v_filter
        and (d."tsv" @@ v_web
          or (v_prefix is not null and d."tsv" @@ v_prefix)
          or d."title_search" operator(extensions.%) v_norm)
      order by score desc, d."subject_type", d."subject_id"
      limit 500
    ),
    ok as materialized (
      select t.subject_type, r.id
      from (select distinct x.subject_type from pool x) t
      cross join lateral "better_supabase"."can_subjects"(t.subject_type, array(select y.subject_id from pool y where y.subject_type = t.subject_type), 'read') r(id)
    ),
    lim as (
      select d."tenant_id" as tenant, d."subject_type" as subject_type, d."subject_id" as subject_id,
          d."title" as title, d."url" as url, d."body" as body, d."facets" as facets, d."sort_key" as sort_key, h.score
      from pool h
      join "better_supabase"."search_documents" d on d."subject_type" = h.subject_type and d."subject_id" = h.subject_id
      where (v_cur is null
          or h.score < (v_cur ->> 's')::numeric
          or (h.score = (v_cur ->> 's')::numeric and (h.subject_type, h.subject_id) > (v_cur ->> 't', v_cur ->> 'i')))
        and exists (select 1 from ok where ok.subject_type = h.subject_type and ok.id = h.subject_id)
      order by h.score desc, h.subject_type, h.subject_id
      limit v_size + 1
    ),
    page as (
      select l.*, row_number() over (order by l.score desc, l.subject_type, l.subject_id) as rn from lim l
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'organizationId', p.tenant,
        'subjectType', p.subject_type,
        'subjectId', p.subject_id,
        'title', p.title,
        'url', p.url,
        'snippet', case when p.body is null then null
          else ts_headline('simple', p.body, coalesce(v_prefix, v_web), 'StartSel="", StopSel="", MaxWords=20, MinWords=8, MaxFragments=1')
        end,
        'score', case when p.score is null then null else round(p.score, 6) end,
        'facets', p.facets
      ) order by p.rn) filter (where p.rn <= v_size), '[]'::jsonb),
      count(*) > v_size,
      (select jsonb_build_object('m', v_mode, 'h', v_hash, 'k', l.sort_key, 'i', l.subject_id, 't', l.subject_type, 's', l.score)
        from page l where l.rn = v_size)
    into v_items, v_more, v_last
    from page p;
  end if;
  if v_more then
    v_next := translate(encode(convert_to(v_last::text, 'UTF8'), 'base64'), E'+/=\n', '-_');
  end if;
  return jsonb_build_object('items', v_items, 'nextCursor', v_next);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.search_recents (
  max_results integer DEFAULT 10,
  types       text[]  DEFAULT NULL::text[]
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with s as materialized (
    select s.subject_type, s.subject_id, s.opened_at, s.starred_at, s.opened_at as at
    from "better_supabase"."search_user_state"() s
    where s.opened_at is not null
      and (search_recents.types is null or s.subject_type = any (search_recents.types))
  ),
  ok as materialized (
    select t.subject_type, r.id
    from (select distinct s.subject_type from s) t
    cross join lateral "better_supabase"."can_subjects"(t.subject_type, array(select y.subject_id from s y where y.subject_type = t.subject_type), 'read') r(id)
  )
  select coalesce(jsonb_agg(x.item order by x.at desc), '[]'::jsonb)
  from (
    select s.at, jsonb_build_object(
      'subjectType', s.subject_type,
      'subjectId', s.subject_id,
      'title', "better_supabase"."subject_title"(s.subject_type, s.subject_id),
      'url', "better_supabase"."subject_url"(s.subject_type, s.subject_id),
      'openedAt', s.opened_at,
      'starredAt', s.starred_at
    ) as item
    from s
    join ok on ok.subject_type = s.subject_type and ok.id = s.subject_id
    order by s.at desc
    limit least(greatest(coalesce(search_recents.max_results, 10), 1), 100)
  ) x
$function$;
