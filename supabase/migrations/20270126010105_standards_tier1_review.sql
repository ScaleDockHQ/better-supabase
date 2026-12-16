SET local check_function_bodies = off;

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD COLUMN "pending_response_code" text;

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD COLUMN "pending_response_id" uuid;

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD COLUMN "pending_response_at" timestamp WITH time zone;

CREATE OR REPLACE FUNCTION api.accept_e_invoice (
  delivery  uuid,
  issued_on date DEFAULT NULL::date
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."accept_e_invoice"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.release_e_invoice_response (
  delivery    uuid,
  response_id uuid
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."release_e_invoice_response"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.reserve_e_invoice_response (
  delivery       uuid,
  response_code  text,
  replace_unsent boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."reserve_e_invoice_response"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.accept_e_invoice (
  delivery  uuid,
  issued_on date DEFAULT NULL::date
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_invoice jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = accept_e_invoice.delivery and x."direction" = 'inbound' and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."invoice_id" is null then
    raise exception 'no such received bill you can accept' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_invoice := "better_supabase"."issue_invoice"(v_delivery."invoice_id", accept_e_invoice.issued_on);
  return jsonb_build_object('invoice', v_invoice, 'delivery', "better_supabase"."set_e_invoice_delivery_state"(v_delivery."id", 'approved'));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.knowledge_search (
  tenant          uuid,
  query_embedding extensions.vector DEFAULT NULL::extensions.vector,
  query_text      text              DEFAULT NULL::text,
  scopes          jsonb             DEFAULT NULL::jsonb,
  k               integer           DEFAULT 8,
  filter          jsonb             DEFAULT NULL::jsonb,
  collections     uuid[]            DEFAULT NULL::uuid[],
  priority_order  boolean           DEFAULT true,
  model           text              DEFAULT NULL::text,
  ef_search       integer           DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  SET plan_cache_mode TO 'force_custom_plan'
  AS $function$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and (x."collection_id" is null or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled'))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and (x."collection_id" is null or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled'))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q) as text_score
    from "better_supabase"."knowledge_chunks" t, websearch_to_tsquery('simple'::regconfig, knowledge_search.query_text) q
    where knowledge_search.query_text is not null and t."tsv" @@ q
      and t."document_id" in (select docs.id from docs)
    order by text_score desc
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, row_number() over (order by x.text_score desc) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.document_id::text || '#' || r.idx::text, 'organization_id', r.doc_tenant, 'content', r.content, 'metadata', r.metadata, 'title', r.title, 'score', r.score) order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select f.document_id, f.idx, t."content" as content, t."metadata" as metadata, docs.title, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority, f.score
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
    order by rank_priority desc, f.score desc, f.document_id, f.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_eval_monitor_samples (
  monitor  uuid,
  max_rows integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = list_eval_monitor_samples.monitor;
  if not found then
    raise exception 'No eval monitor %', list_eval_monitor_samples.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if not v_monitor."enabled" then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'run_id', p.id, 'model', p.model, 'response_id', p.response_id, 'ended_at', p.ended_at, 'input', p.input, 'output', p.output
    ) order by p.ended_at, p.id), '[]'::jsonb)
    from (
      select x."id" as id, x."model" as model, x."provider_generation_id" as response_id, x."ended_at" as ended_at,
        (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(q."parts") = 'array' then q."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as input, (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as output
      from "better_supabase"."ai_runs" x
      join "better_supabase"."ai_chats" c on c."id" = x."chat_id" and not c."is_temporary"
      join "better_supabase"."ai_messages" a on a."chat_id" = x."chat_id" and a."id" = x."assistant_message_id"
      join "better_supabase"."ai_messages" q on q."chat_id" = a."chat_id" and q."id" = a."parent_id"
      where x."status" = 'completed'
        and x."started_at" >= v_monitor."created_at" and x."ended_at" >= now() - interval '7 days'
        and (v_monitor."tenant_id" is null or x."tenant_id" = v_monitor."tenant_id")
        and (v_monitor."agent_id" is null or x."agent_id"::text = v_monitor."agent_id")
        and ('x' || substr(md5(v_monitor."id"::text || ':' || x."id"::text), 1, 7))::bit(28)::integer % 10000 < v_monitor."sample_bps"
        and (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') is not null
        and not exists (select 1 from "better_supabase"."eval_monitor_scores" y where y."monitor_id" = v_monitor."id" and y."run_id" = x."id")
      order by x."ended_at", x."id"
      limit least(greatest(coalesce(list_eval_monitor_samples.max_rows, 50), 1), 500)
    ) p
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.memory_search (
  tenant          uuid,
  query_embedding extensions.vector DEFAULT NULL::extensions.vector,
  query_text      text              DEFAULT NULL::text,
  ns              jsonb             DEFAULT '{}'::jsonb,
  k               integer           DEFAULT 8,
  model           text              DEFAULT NULL::text,
  origins         text[]            DEFAULT NULL::text[]
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_scope text;
  v_agent uuid;
  v_chat uuid;
  v_project uuid;
  v_subject_type text;
  v_subject_id text;
  v_private boolean;
  v_owner uuid;
  v_rows jsonb;
  v_candidates integer := least(greatest(memory_search.k, 1) * 4, 400);
  v_scan text := current_setting('hnsw.iterative_scan', true);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_scope := coalesce(memory_search.ns ->> 'scope', 'user');
  v_agent := (memory_search.ns ->> 'agent_id')::uuid;
  v_chat := (memory_search.ns ->> 'chat_id')::uuid;
  v_project := (memory_search.ns ->> 'project_id')::uuid;
  v_subject_type := nullif(memory_search.ns ->> 'subject_type', '');
  v_subject_id := nullif(memory_search.ns ->> 'subject_id', '');
  v_private := coalesce((memory_search.ns ->> 'private')::boolean, false);
  v_owner := case when v_scope in ('organization', 'record') and not v_private then null when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then (memory_search.ns ->> 'owner_id')::uuid else auth.uid() end;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or not coalesce(better_supabase.can('tenant', memory_search.tenant, 'memory.read'), false)) then
    raise exception 'you may not use memory here' using errcode = '42501', hint = 'MEMORY_FORBIDDEN';
  end if;
  if v_scope not in ('user', 'agent', 'chat', 'project', 'organization', 'record')
    or (v_scope = 'agent') <> (v_agent is not null)
    or (v_scope = 'chat') <> (v_chat is not null)
    or (v_scope = 'project') <> (v_project is not null)
    or (v_scope = 'record') <> (v_subject_id is not null)
    or (v_subject_id is not null) <> (v_subject_type is not null)
    or (v_owner is null and (v_scope not in ('organization', 'record') or v_private)) then
    raise exception 'ns % is not a memory namespace', memory_search.ns using errcode = '22023', hint = 'MEMORY_NAMESPACE';
  end if;
  if memory_search.query_embedding is not null and memory_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'MEMORY_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  with scoped as materialized (
    select x."id" as id from "better_supabase"."memories" x
    where x."tenant_id" = memory_search.tenant and x."owner_id" is not distinct from v_owner and x."scope" = v_scope and x."agent_id" is not distinct from v_agent and x."chat_id" is not distinct from v_chat and x."project_id" is not distinct from v_project and x."subject_type" is not distinct from v_subject_type and x."subject_id" is not distinct from v_subject_id and x."superseded_by" is null and x."archived_at" is null and (x."expires_at" is null or x."expires_at" > now()) and x."kind" = 'archival'
      and (memory_search.origins is null or x."origin" = any(memory_search.origins))
  ),
  index_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) memory_search.query_embedding as distance
    from "better_supabase"."memories" t
    where memory_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = memory_search.model and t."id" in (select scoped.id from scoped)
      and (select count(*) from scoped) > 10000
    order by t."embedding" operator(extensions.<=>) memory_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."id" as id, t."embedding" operator(extensions.<=>) memory_search.query_embedding as distance
      from "better_supabase"."memories" t
      where memory_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = memory_search.model and t."id" in (select scoped.id from scoped)
      order by (t."embedding" operator(extensions.<=>) memory_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  text_ranked as (
    select t."id" as id, row_number() over (order by ts_rank_cd(t."tsv", q) desc) as rank
    from "better_supabase"."memories" t, websearch_to_tsquery('simple'::regconfig, memory_search.query_text) q
    where memory_search.query_text is not null and t."tsv" @@ q and t."id" in (select scoped.id from scoped)
    limit v_candidates
  ),
  fused as materialized (
    select r.id, r.distance, r.score * coalesce(t."confidence", 1) as score
    from (
      select coalesce(v.id, x.id) as id, v.distance,
        coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as score
      from vector_ranked v full join text_ranked x on x.id = v.id
    ) r join "better_supabase"."memories" t on t."id" = r.id
    order by score desc
    limit least(greatest(memory_search.k, 1), 100)
  ),
  used as (
    update "better_supabase"."memories" t set "use_count" = t."use_count" + 1, "last_used_at" = now()
    from fused f where t."id" = f.id
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'tenant_id', t."tenant_id", 'owner_id', t."owner_id", 'scope', t."scope", 'agent_id', t."agent_id", 'chat_id', t."chat_id", 'project_id', t."project_id", 'kind', t."kind", 'path', t."path", 'content', t."content", 'version', t."version", 'embedding_model', t."embedding_model", 'source_message_id', t."source_message_id", 'subject_type', t."subject_type", 'subject_id', t."subject_id", 'category', t."category", 'confidence', t."confidence", 'expires_at', t."expires_at", 'use_count', t."use_count", 'last_used_at', t."last_used_at", 'origin', t."origin", 'created_by', t."created_by", 'created_at', t."created_at", 'updated_at', t."updated_at") || jsonb_build_object('score', f.score, 'rank', f.rank) || case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then jsonb_build_object('similarity', 1 - f.distance) else '{}'::jsonb end order by f.rank), '[]')
  into v_rows
  from (select g.*, row_number() over (order by g.score desc) as rank from fused g) f join "better_supabase"."memories" t on t."id" = f.id;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.probe_knowledge_recall (
  tenant    uuid    DEFAULT NULL::uuid,
  sample    integer DEFAULT 50,
  k         integer DEFAULT 8,
  ef_search integer DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.recall_ai_messages (
  tenant          uuid,
  query_embedding extensions.vector,
  model           text,
  k               integer           DEFAULT 5,
  exclude_chat    uuid              DEFAULT NULL::uuid,
  owner           uuid              DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_user uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then recall_ai_messages.owner else auth.uid() end;
  v_rows jsonb;
  v_scan text := current_setting('hnsw.iterative_scan', true);
begin
  if recall_ai_messages.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'MEMORY_MODEL_REQUIRED';
  end if;
  if v_user is null then
    return '[]';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  with index_hits as materialized (
    select x."chat_id" as chat_id, x."message_id" as message_id, x."embedding" operator(extensions.<=>) recall_ai_messages.query_embedding as distance
    from "better_supabase"."memory_message_embeddings" x
    where x."user_id" = v_user and x."tenant_id" = recall_ai_messages.tenant
      and x."embedding_model" = recall_ai_messages.model
      and x."chat_id" is distinct from recall_ai_messages.exclude_chat
      and (select count(*) from (select 1 from "better_supabase"."memory_message_embeddings" x where x."user_id" = v_user and x."tenant_id" = recall_ai_messages.tenant
      and x."embedding_model" = recall_ai_messages.model
      and x."chat_id" is distinct from recall_ai_messages.exclude_chat limit 10001) s) > 10000
    order by x."embedding" operator(extensions.<=>) recall_ai_messages.query_embedding
    limit least(greatest(recall_ai_messages.k, 1), 50)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least(greatest(recall_ai_messages.k, 1), 50)
    union all
    select * from (
      select x."chat_id" as chat_id, x."message_id" as message_id, x."embedding" operator(extensions.<=>) recall_ai_messages.query_embedding as distance
      from "better_supabase"."memory_message_embeddings" x
      where x."user_id" = v_user and x."tenant_id" = recall_ai_messages.tenant
      and x."embedding_model" = recall_ai_messages.model
      and x."chat_id" is distinct from recall_ai_messages.exclude_chat
      order by (x."embedding" operator(extensions.<=>) recall_ai_messages.query_embedding) + 0
      limit least(greatest(recall_ai_messages.k, 1), 50)
    ) e where (select count(*) from index_hits) < least(greatest(recall_ai_messages.k, 1), 50)
  )
  select coalesce(jsonb_agg(jsonb_build_object('chat_id', r.chat_id, 'message_id', r.message_id, 'rank', r.rank) || case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then jsonb_build_object('similarity', 1 - r.distance) else '{}'::jsonb end order by r.rank), '[]')
  into v_rows
  from (
    select h.*, row_number() over (order by h.distance) as rank from vector_hits h
  ) r;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_ai_notice (
  chat    uuid,
  version text,
  locale  text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."ai_notice_receipts";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not "better_supabase"."ai_chat_can_read"(record_ai_notice.chat) then
    raise exception 'No chat %', record_ai_notice.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if coalesce(length(trim(record_ai_notice.version)), 0) not between 1 and 100 then
    raise exception 'a notice version has 1 to 100 characters' using errcode = '22023', hint = 'AI_NOTICE_INVALID';
  end if;
  if length(nullif(trim(record_ai_notice.locale), '')) not between 2 and 35 then
    raise exception 'a notice locale is a language tag of 2 to 35 characters' using errcode = '22023', hint = 'AI_NOTICE_INVALID';
  end if;
  insert into "better_supabase"."ai_notice_receipts" ("chat_id", "user_id", "notice_version", "locale")
  values (record_ai_notice.chat, auth.uid(), trim(record_ai_notice.version), nullif(trim(record_ai_notice.locale), ''))
  on conflict ("chat_id", "user_id", "notice_version") do nothing;
  select * into v_row from "better_supabase"."ai_notice_receipts" x
  where x."chat_id" = record_ai_notice.chat and x."user_id" = auth.uid() and x."notice_version" = trim(record_ai_notice.version);
  return jsonb_build_object('chat_id', v_row."chat_id", 'user_id', v_row."user_id", 'version', v_row."notice_version", 'locale', v_row."locale", 'shown_at', v_row."shown_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_e_invoice_response (
  delivery      uuid,
  response_code text,
  reason        text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_from text;
  v_code text := upper(trim(record_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_code is null or v_code not in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD') then
    raise exception 'a response code is AB, IP, UQ, CA, RE, AP or PD' using errcode = '22023', hint = 'E_INVOICE_RESPONSE_INVALID';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = record_e_invoice_response.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if v_from in ('ready', 'unmatched') then
    raise exception 'only a document that was sent or received has a response' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_delivery."direction" = 'inbound' and v_code in ('CA', 'RE', 'AP', 'PD') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  v_changes := not coalesce(v_code = v_delivery."response_code", false)
    and (case v_code when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end) >= (case v_delivery."response_code" when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end)
    and not (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from));
  if v_delivery."pending_response_at" > now() - interval '5 minutes' and v_delivery."pending_response_code" <> v_code then
    raise exception 'the answer % is being sent to the seller', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  if not v_changes then
    update "better_supabase"."e_invoice_deliveries" x set "pending_response_code" = null, "pending_response_id" = null, "pending_response_at" = null
    where x."id" = v_delivery."id" and x."pending_response_code" = v_code;
    return jsonb_build_object('changed', false, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "response_code" = v_code,
    "pending_response_code" = null, "pending_response_id" = null, "pending_response_at" = null,
    "reason" = left(nullif(trim(record_e_invoice_response.reason), ''), 2000),
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  select * into v_row from "better_supabase"."invoices" x
  where x."id" = v_delivery."invoice_id" and x."tenant_id" = v_delivery."tenant_id";
  if v_row."id" is not null then
    perform "better_supabase".emit_event('invoice.e_invoice_responded', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_responded',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_responded',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction")
  );
    if v_from is distinct from v_to and v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_from is distinct from v_to and v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_from is distinct from v_to then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('changed', true, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.release_e_invoice_response (
  delivery    uuid,
  response_id uuid
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select better_supabase.raise_actor_readonly() where not (better_supabase.actor_may_write());

  update "better_supabase"."e_invoice_deliveries" x set "pending_response_at" = null
  where x."id" = release_e_invoice_response.delivery
    and x."pending_response_id" = release_e_invoice_response.response_id
    and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false));
$function$;

CREATE OR REPLACE FUNCTION better_supabase.reserve_e_invoice_response (
  delivery       uuid,
  response_code  text,
  replace_unsent boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_from text;
  v_code text := upper(trim(reserve_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_code is null or v_code not in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD') then
    raise exception 'a response code is AB, IP, UQ, CA, RE, AP or PD' using errcode = '22023', hint = 'E_INVOICE_RESPONSE_INVALID';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = reserve_e_invoice_response.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if v_from in ('ready', 'unmatched') then
    raise exception 'only a document that was sent or received has a response' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_delivery."direction" = 'inbound' and v_code in ('CA', 'RE', 'AP', 'PD') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  v_changes := not coalesce(v_code = v_delivery."response_code", false)
    and (case v_code when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end) >= (case v_delivery."response_code" when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end)
    and not (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from));
  if v_delivery."direction" <> 'inbound' then
    raise exception 'only a received document is answered' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if not v_changes then
    return jsonb_build_object('reserved', false, 'responseId', null, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
  end if;
  if v_delivery."pending_response_at" > now() - interval '5 minutes' then
    raise exception 'the answer % is being sent to the seller', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  if v_delivery."pending_response_code" <> v_code and not coalesce(reserve_e_invoice_response.replace_unsent, false) then
    raise exception 'the answer % failed to send but may have reached the seller; send it again, or replace it when you know it did not', v_delivery."pending_response_code" using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "pending_response_id" = case when x."pending_response_code" = v_code then x."pending_response_id" else gen_random_uuid() end,
    "pending_response_code" = v_code,
    "pending_response_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  return jsonb_build_object('reserved', true, 'responseId', v_delivery."pending_response_id", 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_e_invoice_delivery_state (
  delivery   uuid,
  state      text,
  reason     text DEFAULT NULL::text,
  invoice    uuid DEFAULT NULL::uuid,
  message_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_target uuid;
  v_from text;
  v_to text := set_e_invoice_delivery_state.state;
  v_message text := nullif(trim(set_e_invoice_delivery_state.message_id), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = set_e_invoice_delivery_state.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  if v_delivery."direction" = 'inbound' and v_to in ('approved', 'rejected') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
    if v_delivery."pending_response_code" in ('CA', 'RE', 'AP', 'PD')
      and (v_delivery."pending_response_code" = 'RE') <> (v_to = 'rejected') then
      raise exception 'another answer is being sent to the seller, or may have reached them; send it again first' using errcode = 'PT409', hint = 'E_INVOICE_RESPONSE_PENDING';
    end if;
  end if;
  v_from := v_delivery."state";
  if not (
    (v_from = 'ready' and v_to in ('queued', 'rejected'))
    or (v_from = 'queued' and v_to in ('pending', 'delivered', 'rejected'))
    or (v_from = 'pending' and v_to in ('delivered', 'rejected'))
    or (v_from = 'delivered' and v_to in ('approved', 'rejected'))
    or (v_from = 'received' and v_to in ('approved', 'rejected'))
    or (v_from = 'unmatched' and v_to in ('received', 'unmatched'))
  ) then
    raise exception 'the delivery can''t move from its state to that one; see the e-invoicing delivery states' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_message is not null and v_delivery."message_id" is not null and v_message <> v_delivery."message_id" then
    raise exception 'the delivery already has another message id' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_message := coalesce(v_delivery."message_id", v_message);
  if v_message is null and v_to <> 'rejected' then
    raise exception 'a ready delivery is queued with the message id the channel gave it' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_target := coalesce(set_e_invoice_delivery_state.invoice, v_delivery."invoice_id");
  if v_to = 'received' and v_target is null then
    raise exception 'a received delivery names the invoice it became' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if v_target is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_target and x."tenant_id" = v_delivery."tenant_id";
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "reason" = nullif(trim(set_e_invoice_delivery_state.reason), ''),
    "invoice_id" = v_target,
    "message_id" = v_message,
    "retention_required" = x."retention_required" or v_message is not null,
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  if v_row."id" is not null then
    if v_to = 'queued' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'approved' then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION public.search_notes (
  query     extensions.vector,
  k         integer           DEFAULT 10,
  ef_search integer           DEFAULT NULL::integer
)
  RETURNS SETOF public.notes
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select t.* from (
  with index_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
    from "public"."notes" t
    where t."embedding" is not null
      and (select count(*) from (select 1 from "public"."notes" t where t."embedding" is not null limit 10001) s) > 10000
    order by t."embedding" operator(extensions.<=>) query
    limit least(greatest(k, 1), 1000)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least(greatest(k, 1), 1000)
    union all
    select * from (
      select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
      from "public"."notes" t
      where t."embedding" is not null
      order by (t."embedding" operator(extensions.<=>) query) + 0
      limit least(greatest(k, 1), 1000)
    ) e where (select count(*) from index_hits) < least(greatest(k, 1), 1000)
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  fused as (
    select v.id, 1 - v.distance as score from vector_ranked v
  )
  select f.id, f.score::double precision as score, row_number() over (order by f.score::double precision desc) as ord from fused f
  order by ord
  limit least(greatest(k, 1), 1000)
  ) r
  join "public"."notes" t on t."id" = r.id
  order by r.ord;
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$function$;

CREATE OR REPLACE FUNCTION public.search_notes_scores (
  query     extensions.vector,
  k         integer           DEFAULT 10,
  ef_search integer           DEFAULT NULL::integer
)
  RETURNS TABLE (
    id    jsonb,
    score double precision,
    rank  bigint
  )
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select to_jsonb(r.id), case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then r.score else 1.0::double precision / r.ord end, r.ord from (
  with index_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
    from "public"."notes" t
    where t."embedding" is not null
      and (select count(*) from (select 1 from "public"."notes" t where t."embedding" is not null limit 10001) s) > 10000
    order by t."embedding" operator(extensions.<=>) query
    limit least(greatest(k, 1), 1000)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least(greatest(k, 1), 1000)
    union all
    select * from (
      select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
      from "public"."notes" t
      where t."embedding" is not null
      order by (t."embedding" operator(extensions.<=>) query) + 0
      limit least(greatest(k, 1), 1000)
    ) e where (select count(*) from index_hits) < least(greatest(k, 1), 1000)
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  fused as (
    select v.id, 1 - v.distance as score from vector_ranked v
  )
  select f.id, f.score::double precision as score, row_number() over (order by f.score::double precision desc) as ord from fused f
  order by ord
  limit least(greatest(k, 1), 1000)
  ) r
  order by r.ord;
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."accept_e_invoice"(uuid, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."accept_e_invoice"(uuid, date) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."release_e_invoice_response"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."release_e_invoice_response"(uuid, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."reserve_e_invoice_response"(uuid, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."reserve_e_invoice_response"(uuid, text, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."accept_e_invoice"(uuid, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."accept_e_invoice"(uuid, date) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."release_e_invoice_response"(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."release_e_invoice_response"(uuid, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."reserve_e_invoice_response"(uuid, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."reserve_e_invoice_response"(uuid, text, boolean) TO "authenticated", "service_role";
