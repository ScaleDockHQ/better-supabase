-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- forms: version 2 to 3. Version schemas declare draft-07, the rules pg_jsonschema checks by, and email, url and date fields carry a pattern, because pg_jsonschema 0.3.4 and later assert no format. The step rewrites the stored schemas that still declare 2020-12.
update "better_supabase"."form_versions" v
set "schema" = v."schema" || jsonb_build_object(
  '$schema', 'http://json-schema.org/draft-07/schema#'::text,
  'properties', coalesce((
    select jsonb_object_agg(p.key, case p.value ->> 'format'
      when 'email' then p.value || jsonb_build_object('pattern', '^[a-zA-Z0-9.!#$%&''*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$'::text)
      when 'uri' then p.value || jsonb_build_object('pattern', '^[a-zA-Z][a-zA-Z0-9+.-]*:'::text)
      when 'date' then p.value || jsonb_build_object('pattern', '^(?:(?:\d\d[2468][048]|\d\d[13579][26]|\d\d0[48]|[02468][048]00|[13579][26]00)-02-29|\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-8])))$'::text)
      else p.value end)
    from jsonb_each(v."schema" -> 'properties') p), '{}'::jsonb))
where v."schema" ->> '$schema' = 'https://json-schema.org/draft/2020-12/schema';
