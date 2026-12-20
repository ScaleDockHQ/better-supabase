-- better-supabase module: forms
-- @bsb-block forms@3 managed
-- @bsb-hash sha256:981f0b6e27ae7cf723ce778c5f7b1b2347a1d2a25e2245fce1f32e6c174aaff9
-- Forms with numbered versions (steps and show or skip logic), a draft-07 JSON Schema per version that validates every submission, drafts, public links through share-links with a rate limit and a bot-check hook, handlers that turn a submission into a record, scoring against an answer key respondents can't read, and NPS rollups.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."forms" (
  "id"                 uuid        primary key default gen_random_uuid(),
  "tenant_id"          uuid        not null,
  "key"                text        not null constraint bsb_forms_key_check
    check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "title"              text        not null constraint bsb_forms_title_check
    check (length("title") >= 1 and length("title") <= 200),
  "description"        text        constraint bsb_forms_description_check
    check ("description" is null or length("description") <= 2000),
  "status"             text        not null default 'draft' constraint bsb_forms_status_check
    check ("status" in ('draft', 'open', 'closed', 'archived')),
  "current_version_id" uuid,
  "created_by"         uuid,
  "created_at"         timestamptz not null default now(),
  "updated_at"         timestamptz not null default now(),
  unique ("tenant_id", "key")
);

alter table "better_supabase"."forms"
  enable row level security;

revoke all on "better_supabase"."forms" from public, anon, authenticated;

grant select on "better_supabase"."forms" to authenticated;

grant all on "better_supabase"."forms" to service_role;

create policy bsb_forms_read on "better_supabase"."forms"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.read'))));

create table "better_supabase"."form_versions" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "form_id"    uuid        not null references "better_supabase"."forms" ("id") on delete cascade,
  "number"     integer     not null constraint bsb_form_versions_number_check check ("number" > 0),
  "definition" jsonb       not null,
  "schema"     jsonb       not null,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("form_id", "number")
);

alter table "better_supabase"."form_versions"
  enable row level security;

revoke all on "better_supabase"."form_versions" from public, anon, authenticated;

grant select on "better_supabase"."form_versions" to authenticated;

grant all on "better_supabase"."form_versions" to service_role;

create policy bsb_form_versions_read on "better_supabase"."form_versions"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.read'))));

create table "better_supabase"."form_submissions" (
  "id"            uuid        primary key default gen_random_uuid(),
  "tenant_id"     uuid        not null,
  "form_id"       uuid        not null references "better_supabase"."forms" ("id")
    on delete cascade,
  "version_id"    uuid        not null references "better_supabase"."form_versions" ("id")
    on delete cascade,
  "subject_type"  text,
  "subject_id"    text,
  "respondent_id" uuid,
  "answers"       jsonb       not null default '{}'::jsonb
    constraint bsb_form_submissions_answers_check
    check (jsonb_typeof("answers") = 'object' and octet_length("answers"::text) <= 1048576),
  "status"        text        not null default 'submitted'
    constraint bsb_form_submissions_status_check
    check ("status" in ('draft', 'submitted', 'accepted', 'rejected')),
  "source"        text        not null default 'member' constraint bsb_form_submissions_source_check
    check ("source" in ('member', 'public', 'service')),
  "reviewed_by"   uuid,
  "reviewed_at"   timestamptz,
  "archived_at"   timestamptz,
  "created_at"    timestamptz not null default now(),
  "submitted_at"  timestamptz,
  "updated_at"    timestamptz not null default now(),
  constraint bsb_form_submissions_check check (("subject_type" is null) = ("subject_id" is null))
);

create index "form_submissions_form_idx"
  on "better_supabase"."form_submissions" ("form_id", "created_at" desc, "id" desc);

create index "form_submissions_tenant_idx"
  on "better_supabase"."form_submissions" ("tenant_id", "created_at" desc);

create index "form_submissions_version_idx" on "better_supabase"."form_submissions" ("version_id");

create index "form_submissions_respondent_idx"
  on "better_supabase"."form_submissions" ("respondent_id")
  where "respondent_id" is not null;

create index "form_submissions_subject_idx"
  on "better_supabase"."form_submissions" ("subject_type", "subject_id")
  where "subject_type" is not null;

alter table "better_supabase"."form_submissions"
  enable row level security;

revoke all on "better_supabase"."form_submissions" from public, anon, authenticated;

grant select on "better_supabase"."form_submissions" to authenticated;

grant all on "better_supabase"."form_submissions" to service_role;

create policy bsb_form_submissions_read on "better_supabase"."form_submissions"
  for select
  to authenticated
  using
    ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.review'))) or
    "respondent_id" = (select auth.uid()));

alter table "better_supabase"."form_submissions"
  add column "score" numeric;

alter table "better_supabase"."form_submissions"
  add column "max_score" numeric;

alter table "better_supabase"."form_submissions"
  add column "passed" boolean;

alter table "better_supabase"."form_submissions"
  add column "attribution" jsonb constraint bsb_form_submissions_attribution_check
    check (jsonb_typeof("attribution") = 'object' and octet_length("attribution"::text) <= 8192);

-- The correct answers of a scored version, which only definer functions read.
create table "better_supabase"."form_answer_keys" (
  "version_id" uuid        primary key references "better_supabase"."form_versions" ("id")
    on delete cascade,
  "tenant_id"  uuid        not null,
  "answers"    jsonb       not null constraint bsb_form_answer_keys_answers_check
    check (jsonb_typeof("answers") = 'object'),
  "created_at" timestamptz not null default now()
);

alter table "better_supabase"."form_answer_keys"
  enable row level security;

revoke all on "better_supabase"."form_answer_keys" from public, anon, authenticated;

grant all on "better_supabase"."form_answer_keys" to service_role;

-- The schema of one field's answer. Mirrors fieldSchema in
-- core/contracts/form-definition.ts.
create or replace function "better_supabase"."form_field_schema" (
  field jsonb
)
  returns jsonb
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  v_type text := field ->> 'type';
  -- required only asks for the key, so an empty answer needs its own floor.
  v_floor jsonb := case when field -> 'required' = 'true'::jsonb then '1'::jsonb end;
  v_values jsonb;
  v_out jsonb;
begin
  select coalesce(jsonb_agg(o.value -> 'value' order by o.ord), '[]'::jsonb) into v_values
    from jsonb_array_elements(coalesce(field -> 'options', '[]'::jsonb)) with ordinality as o(value, ord);
  v_out := case v_type
    when 'text' then jsonb_build_object('type', 'string', 'maxLength', coalesce(field -> 'maxLength', '500'::jsonb))
      || jsonb_strip_nulls(jsonb_build_object('minLength', coalesce(field -> 'minLength', v_floor), 'pattern', field -> 'pattern'))
    when 'textarea' then jsonb_build_object('type', 'string', 'maxLength', coalesce(field -> 'maxLength', '10000'::jsonb))
      || jsonb_strip_nulls(jsonb_build_object('minLength', coalesce(field -> 'minLength', v_floor), 'pattern', field -> 'pattern'))
    when 'email' then jsonb_build_object('type', 'string', 'format', 'email', 'pattern', '^[a-zA-Z0-9.!#$%&''*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$'::text, 'maxLength', 320)
    when 'url' then jsonb_build_object('type', 'string', 'format', 'uri', 'pattern', '^[a-zA-Z][a-zA-Z0-9+.-]*:'::text, 'maxLength', 2000)
    when 'number' then jsonb_build_object('type', 'number') || jsonb_strip_nulls(jsonb_build_object('minimum', field -> 'min', 'maximum', field -> 'max'))
    when 'integer' then jsonb_build_object('type', 'integer') || jsonb_strip_nulls(jsonb_build_object('minimum', field -> 'min', 'maximum', field -> 'max'))
    when 'date' then jsonb_build_object('type', 'string', 'format', 'date', 'pattern', '^(?:(?:\d\d[2468][048]|\d\d[13579][26]|\d\d0[48]|[02468][048]00|[13579][26]00)-02-29|\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-8])))$'::text)
    when 'bool' then '{"type": "boolean"}'::jsonb
    when 'consent' then '{"type": "boolean", "const": true}'::jsonb
    when 'option' then jsonb_build_object('type', 'string', 'enum', v_values)
    when 'multi' then jsonb_build_object('type', 'array', 'items', jsonb_build_object('type', 'string', 'enum', v_values), 'uniqueItems', true)
      || jsonb_strip_nulls(jsonb_build_object('minItems', coalesce(field -> 'min', v_floor), 'maxItems', field -> 'max'))
    when 'nps' then '{"type": "integer", "minimum": 0, "maximum": 10}'::jsonb
    when 'scale' then jsonb_build_object('type', 'integer', 'minimum', coalesce(field -> 'min', '1'::jsonb), 'maximum', coalesce(field -> 'max', '5'::jsonb))
    when 'matrix' then jsonb_build_object('type', 'object', 'additionalProperties', false,
        'properties', coalesce((select jsonb_object_agg(r.value ->> 'value', jsonb_build_object('type', 'string', 'enum', v_values))
          from jsonb_array_elements(coalesce(field -> 'rows', '[]'::jsonb)) r(value)), '{}'::jsonb))
      || case when field -> 'required' = 'true'::jsonb and jsonb_array_length(coalesce(field -> 'rows', '[]'::jsonb)) > 0
        then jsonb_build_object('required', (select jsonb_agg(r.value -> 'value' order by r.ord)
          from jsonb_array_elements(field -> 'rows') with ordinality as r(value, ord))) else '{}'::jsonb end
    else '{}'::jsonb
  end;
  return v_out || jsonb_strip_nulls(jsonb_build_object('title', field -> 'label', 'description', field -> 'help'));
end;
$$;

revoke execute
  on function "better_supabase"."form_field_schema"(jsonb)
  from public, anon, authenticated;

-- The schema a showIf condition holds under, as an if.
create or replace function "better_supabase"."form_condition_schema" (
  condition jsonb
)
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select jsonb_build_object(
    'properties', jsonb_build_object(condition ->> 'field',
      case
        when condition ? 'equals' then jsonb_build_object('const', condition -> 'equals')
        when condition ? 'in' then jsonb_build_object('enum', condition -> 'in')
        else '{"not": {"enum": [null, "", []]}}'::jsonb
      end),
    'required', jsonb_build_array(condition ->> 'field'))
$$;

revoke execute
  on function "better_supabase"."form_condition_schema"(jsonb)
  from public, anon, authenticated;

-- The draft-07 JSON Schema a version's answers validate against. Mirrors
-- formSchema in core/contracts/form-definition.ts: a required field with a
-- showIf (its own or its step's) is required only while the condition holds.
create or replace function "better_supabase"."form_schema" (
  definition jsonb
)
  returns jsonb
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  v_properties jsonb := '{}'::jsonb;
  v_required jsonb := '[]'::jsonb;
  v_conditional jsonb := '[]'::jsonb;
  v_conditions jsonb;
  v_step jsonb;
  v_field jsonb;
begin
  for v_step in select x from jsonb_array_elements(definition -> 'steps') x loop
    for v_field in select x from jsonb_array_elements(v_step -> 'fields') x loop
      v_properties := v_properties || jsonb_build_object(v_field ->> 'key', "better_supabase"."form_field_schema"(v_field));
      continue when coalesce((v_field ->> 'required')::boolean, false) is false;
      v_conditions := '[]'::jsonb;
      if v_step ? 'showIf' then
        v_conditions := v_conditions || jsonb_build_array("better_supabase"."form_condition_schema"(v_step -> 'showIf'));
      end if;
      if v_field ? 'showIf' then
        v_conditions := v_conditions || jsonb_build_array("better_supabase"."form_condition_schema"(v_field -> 'showIf'));
      end if;
      if jsonb_array_length(v_conditions) = 0 then
        v_required := v_required || jsonb_build_array(v_field ->> 'key');
      else
        v_conditional := v_conditional || jsonb_build_array(jsonb_build_object(
          'if', case when jsonb_array_length(v_conditions) = 1 then v_conditions -> 0 else jsonb_build_object('allOf', v_conditions) end,
          'then', jsonb_build_object('required', jsonb_build_array(v_field ->> 'key'))));
      end if;
    end loop;
  end loop;
  return jsonb_build_object('$schema', 'http://json-schema.org/draft-07/schema#', 'type', 'object', 'properties', v_properties, 'additionalProperties', false)
    || case when jsonb_array_length(v_required) > 0 then jsonb_build_object('required', v_required) else '{}'::jsonb end
    || case when jsonb_array_length(v_conditional) > 0 then jsonb_build_object('allOf', v_conditional) else '{}'::jsonb end;
end;
$$;

revoke execute on function "better_supabase"."form_schema"(jsonb) from public, anon, authenticated;

-- Checks a definition (its shape, then what the shape can't say, as
-- formDefinitionProblems does) and copies each customField's definition in.
create or replace function "better_supabase"."form_resolve" (
  tenant     uuid,
  definition jsonb
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_errors text[];
  v_problem text;
  v_steps jsonb := '[]'::jsonb;
  v_fields jsonb;
  v_step jsonb;
  v_field jsonb;
  v_custom jsonb;
  v_options jsonb;
  v_step_keys text[] := '{}';
  v_keys text[] := '{}';
  v_scored boolean := false;
begin
  v_errors := extensions.jsonschema_validation_errors('{"$schema":"http://json-schema.org/draft-07/schema#","type":"object","required":["steps"],"additionalProperties":false,"properties":{"steps":{"type":"array","minItems":1,"maxItems":50,"items":{"type":"object","required":["key","fields"],"additionalProperties":false,"properties":{"key":{"type":"string","pattern":"^[a-z][a-zA-Z0-9_]{0,62}$"},"title":{"type":"string","maxLength":200},"description":{"type":"string","maxLength":2000},"showIf":{"type":"object","required":["field"],"minProperties":2,"maxProperties":2,"additionalProperties":false,"properties":{"field":{"type":"string","pattern":"^[a-z][a-zA-Z0-9_]{0,62}$"},"equals":{},"in":{"type":"array","minItems":1,"maxItems":500},"filled":{"const":true}}},"fields":{"type":"array","minItems":1,"maxItems":200,"items":{"type":"object","required":["key"],"anyOf":[{"required":["label"]},{"required":["customField"]}],"additionalProperties":false,"properties":{"key":{"type":"string","pattern":"^[a-z][a-zA-Z0-9_]{0,62}$"},"label":{"type":"string","minLength":1,"maxLength":200},"autocomplete":{"type":"string","pattern":"^(?:on|off|(?:section-[a-z0-9-]{1,64} )?(?:(?:shipping|billing) )?(?:(?:home|work|mobile|fax|pager) )?(?:name|honorific-prefix|given-name|additional-name|family-name|honorific-suffix|nickname|username|new-password|current-password|one-time-code|organization-title|organization|street-address|address-line1|address-line2|address-line3|address-level4|address-level3|address-level2|address-level1|country|country-name|postal-code|cc-name|cc-given-name|cc-additional-name|cc-family-name|cc-number|cc-exp|cc-exp-month|cc-exp-year|cc-csc|cc-type|transaction-currency|transaction-amount|language|bday|bday-day|bday-month|bday-year|sex|url|photo|tel|tel-country-code|tel-national|tel-area-code|tel-local|tel-local-prefix|tel-local-suffix|tel-extension|email|impp)(?: webauthn)?)$"},"type":{"enum":["text","textarea","email","url","number","integer","date","bool","consent","option","multi","json","nps","scale","matrix"]},"required":{"type":"boolean"},"help":{"type":"string","maxLength":1000},"placeholder":{"type":"string","maxLength":200},"options":{"type":"array","minItems":1,"maxItems":500,"items":{"type":"object","required":["value","label"],"additionalProperties":false,"properties":{"value":{"type":"string","minLength":1,"maxLength":200},"label":{"type":"string","minLength":1,"maxLength":200}}}},"rows":{"type":"array","minItems":1,"maxItems":500,"items":{"type":"object","required":["value","label"],"additionalProperties":false,"properties":{"value":{"type":"string","minLength":1,"maxLength":200},"label":{"type":"string","minLength":1,"maxLength":200}}}},"min":{"type":"number"},"max":{"type":"number"},"minLength":{"type":"integer","minimum":0},"maxLength":{"type":"integer","minimum":1},"pattern":{"type":"string","maxLength":500},"showIf":{"type":"object","required":["field"],"minProperties":2,"maxProperties":2,"additionalProperties":false,"properties":{"field":{"type":"string","pattern":"^[a-z][a-zA-Z0-9_]{0,62}$"},"equals":{},"in":{"type":"array","minItems":1,"maxItems":500},"filled":{"const":true}}},"customField":{"type":"string","pattern":"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"},"correct":{},"points":{"type":"number","minimum":0,"maximum":10000},"meta":{"type":"object","maxProperties":20}}}}}}},"scoring":{"type":"object","additionalProperties":false,"properties":{"passMark":{"type":"number","minimum":0,"maximum":100}}},"timeLimit":{"type":"integer","minimum":10,"maximum":86400}}}'::json, definition::json);
  if cardinality(v_errors) > 0 then
    raise exception 'the form definition is invalid: %', array_to_string(v_errors, '; ')
      using errcode = '22023', detail = to_jsonb(v_errors)::text, hint = 'FORM_DEFINITION_INVALID';
  end if;
  <<steps>>
  for v_step in select x from jsonb_array_elements(definition -> 'steps') x loop
    if (v_step ->> 'key') = any (v_step_keys) then
      v_problem := format('step %s is listed twice', v_step ->> 'key');
      exit;
    end if;
    v_step_keys := v_step_keys || (v_step ->> 'key');
    if v_step ? 'showIf' and not ((v_step -> 'showIf' ->> 'field') = any (v_keys)) then
      v_problem := format('step %s: showIf names %s, which isn''t an earlier field', v_step ->> 'key', v_step -> 'showIf' ->> 'field');
      exit;
    end if;
    v_fields := '[]'::jsonb;
    for v_field in select x from jsonb_array_elements(v_step -> 'fields') x loop
      if (v_field ->> 'key') = any (v_keys) then
        v_problem := format('field %s is listed twice', v_field ->> 'key');
        exit steps;
      end if;
      if v_field ? 'showIf' and not ((v_field -> 'showIf' ->> 'field') = any (v_keys)) then
        v_problem := format('field %s: showIf names %s, which isn''t an earlier field', v_field ->> 'key', v_field -> 'showIf' ->> 'field');
        exit steps;
      end if;
      v_keys := v_keys || (v_field ->> 'key');
      v_custom := null;
      if v_field ? 'customField' then
        select jsonb_strip_nulls(jsonb_build_object('label', d."label", 'type', case d."type" when 'multi_option' then 'multi' when 'user' then 'text' when 'rating' then 'integer' when 'currency' then 'integer' when 'bsn' then 'text' when 'iban' then 'text' when 'phone_e164' then 'text' else d."type" end, 'required', d."required"))
            || case when d."type" = 'rating' then jsonb_build_object('min', 1, 'max', 5) else '{}'::jsonb end
          into v_custom
          from "better_supabase"."field_definitions" d
          where d."id" = (v_field ->> 'customField')::uuid and d."tenant_id" = form_resolve.tenant;
        if v_custom is null then
          v_problem := format('field %s: customField %s is not a field definition in this organization', v_field ->> 'key', v_field ->> 'customField');
        exit steps;
        end if;
        if v_custom ->> 'type' in ('option', 'multi') and not v_field ? 'options' and to_regclass('"better_supabase"."field_options"') is not null then
          execute format('select jsonb_agg(jsonb_build_object(''value'', o."value", ''label'', o."label") order by o."value") from %s o where o."definition_id" = $1', to_regclass('"better_supabase"."field_options"'))
            into v_options using (v_field ->> 'customField')::uuid;
          v_custom := v_custom || jsonb_strip_nulls(jsonb_build_object('options', v_options));
        end if;
        v_field := v_custom || v_field;
      end if;
      if not (v_field ? 'label' and v_field ? 'type') then
        v_problem := format('field %s needs a label and a type, or a customField', v_field ->> 'key');
        exit steps;
      end if;
      if (v_field ->> 'type') in ('option', 'multi') and coalesce(jsonb_array_length(v_field -> 'options'), 0) = 0 then
        v_problem := format('field %s needs options', v_field ->> 'key');
        exit steps;
      end if;
      if (v_field ->> 'type') = 'matrix' and (coalesce(jsonb_array_length(v_field -> 'options'), 0) = 0 or coalesce(jsonb_array_length(v_field -> 'rows'), 0) = 0) then
        v_problem := format('field %s needs rows and options', v_field ->> 'key');
        exit steps;
      end if;
      if (v_field ->> 'type') = 'scale' and coalesce((v_field ->> 'min')::numeric, 1) >= coalesce((v_field ->> 'max')::numeric, 5) then
        v_problem := format('field %s: min must be below max', v_field ->> 'key');
        exit steps;
      end if;
      if v_field ? 'pattern' then
        begin
          perform '' ~ (v_field ->> 'pattern');
        exception when invalid_regular_expression then
          v_problem := format('field %s: pattern is not a valid regular expression', v_field ->> 'key');
        end;
        exit steps when v_problem is not null;
      end if;
      if v_field ? 'correct' then
        v_scored := true;
        if v_field -> 'correct' = 'null'::jsonb then
          v_problem := format('field %s: correct can''t be null', v_field ->> 'key');
          exit steps;
        end if;
        if (v_field ->> 'type') in ('consent', 'json', 'nps', 'matrix') then
          v_problem := format('field %s: a %s field can''t have a correct answer', v_field ->> 'key', v_field ->> 'type');
          exit steps;
        end if;
        if not "better_supabase"."form_correct_fits"(v_field) then
          v_problem := format('field %s: correct isn''t an answer the field takes', v_field ->> 'key');
          exit steps;
        end if;
      elsif v_field ? 'points' then
        v_problem := format('field %s: points need a correct answer', v_field ->> 'key');
        exit steps;
      end if;
      v_fields := v_fields || jsonb_build_array(v_field);
    end loop;
    v_steps := v_steps || jsonb_build_array(jsonb_set(v_step, '{fields}', v_fields));
  end loop;
  if v_problem is null and definition ? 'scoring' and not v_scored then
    v_problem := 'scoring needs a field with a correct answer';
  end if;
  if v_problem is not null then
    v_errors := array[v_problem];
    raise exception 'the form definition is invalid: %', array_to_string(v_errors, '; ')
      using errcode = '22023', detail = to_jsonb(v_errors)::text, hint = 'FORM_DEFINITION_INVALID';
  end if;
  return jsonb_build_object('steps', v_steps)
    || case when definition ? 'scoring' then jsonb_build_object('scoring', definition -> 'scoring') else '{}'::jsonb end
    || case when definition ? 'timeLimit' then jsonb_build_object('timeLimit', definition -> 'timeLimit') else '{}'::jsonb end;
end;
$$;

revoke execute
  on function "better_supabase"."form_resolve"(uuid, jsonb)
  from public, anon, authenticated;

-- Whether a field's correct answer is one it takes. Mirrors correctFits in
-- core/contracts/form-definition.ts.
create or replace function "better_supabase"."form_correct_fits" (
  field jsonb
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select case field ->> 'type'
    when 'text' then jsonb_typeof(field -> 'correct') = 'string'
    when 'textarea' then jsonb_typeof(field -> 'correct') = 'string'
    when 'email' then jsonb_typeof(field -> 'correct') = 'string'
    when 'url' then jsonb_typeof(field -> 'correct') = 'string'
    when 'date' then jsonb_typeof(field -> 'correct') = 'string'
    when 'number' then jsonb_typeof(field -> 'correct') = 'number'
    when 'integer' then case when jsonb_typeof(field -> 'correct') = 'number'
      then (field ->> 'correct')::numeric = trunc((field ->> 'correct')::numeric) else false end
    when 'scale' then case when jsonb_typeof(field -> 'correct') = 'number'
      then (field ->> 'correct')::numeric = trunc((field ->> 'correct')::numeric)
        and (field ->> 'correct')::numeric between coalesce((field ->> 'min')::numeric, 1) and coalesce((field ->> 'max')::numeric, 5)
      else false end
    when 'bool' then jsonb_typeof(field -> 'correct') = 'boolean'
    when 'option' then jsonb_typeof(field -> 'correct') = 'string'
      and exists (select 1 from jsonb_array_elements(coalesce(field -> 'options', '[]'::jsonb)) o where o -> 'value' = field -> 'correct')
    when 'multi' then jsonb_typeof(field -> 'correct') = 'array'
      and jsonb_array_length(field -> 'correct') > 0
      and not exists (
        select 1 from jsonb_array_elements(field -> 'correct') v
        where jsonb_typeof(v) <> 'string'
          or not exists (select 1 from jsonb_array_elements(coalesce(field -> 'options', '[]'::jsonb)) o where o -> 'value' = v))
    else false
  end
$$;

revoke execute
  on function "better_supabase"."form_correct_fits"(jsonb)
  from public, anon, authenticated;

-- Whether a showIf condition holds for the answers. Mirrors conditionHolds in
-- blocks/forms/questionnaire.ts.
create or replace function "better_supabase"."form_condition_holds" (
  condition jsonb,
  answers   jsonb
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select case
    when not answers ? (condition ->> 'field') then false
    when condition ? 'equals' then answers -> (condition ->> 'field') = condition -> 'equals'
    when condition ? 'in' then exists (select 1 from jsonb_array_elements(condition -> 'in') x where x = answers -> (condition ->> 'field'))
    else not (answers -> (condition ->> 'field') in ('null'::jsonb, '""'::jsonb, '[]'::jsonb))
  end
$$;

revoke execute
  on function "better_supabase"."form_condition_holds"(jsonb, jsonb)
  from public, anon, authenticated;

-- Whether an answer earns a field's points: text without case and surrounding
-- spaces, a multi answer as a set, anything else as the same JSON value.
create or replace function "better_supabase"."form_answer_matches" (
  type    text,
  answer  jsonb,
  correct jsonb
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select case
    when type in ('text', 'textarea', 'email', 'url') then jsonb_typeof(answer) = 'string' and jsonb_typeof(correct) = 'string'
      and lower(btrim(answer #>> '{}', ' ')) = lower(btrim(correct #>> '{}', ' '))
    when type = 'multi' then jsonb_typeof(answer) = 'array' and jsonb_typeof(correct) = 'array'
      and answer @> correct and correct @> answer
    else coalesce(answer = correct, false)
  end
$$;

revoke execute
  on function "better_supabase"."form_answer_matches"(text, jsonb, jsonb)
  from public, anon, authenticated;

-- A submission's grade: { score, maxScore, passed } against the answer key
-- (field key to correct answer), or null for a form without one. A field its
-- showIf (or its step's) hides counts toward neither score; passed is null
-- without scoring.passMark. Mirrors formScore in blocks/forms/scoring.ts.
create or replace function "better_supabase"."form_score" (
  definition jsonb,
  answer_key jsonb,
  answers    jsonb
)
  returns jsonb
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  v_step jsonb;
  v_field jsonb;
  v_points numeric;
  v_score numeric := 0;
  v_max numeric := 0;
  v_pass numeric := (definition -> 'scoring' ->> 'passMark')::numeric;
begin
  if answer_key is null or answer_key = '{}'::jsonb then
    return null;
  end if;
  for v_step in select x from jsonb_array_elements(definition -> 'steps') x loop
    continue when v_step ? 'showIf' and not "better_supabase"."form_condition_holds"(v_step -> 'showIf', answers);
    for v_field in select x from jsonb_array_elements(v_step -> 'fields') x loop
      continue when not answer_key ? (v_field ->> 'key');
      continue when v_field ? 'showIf' and not "better_supabase"."form_condition_holds"(v_field -> 'showIf', answers);
      v_points := coalesce((v_field ->> 'points')::numeric, 1);
      v_max := v_max + v_points;
      if answers ? (v_field ->> 'key')
        and "better_supabase"."form_answer_matches"(v_field ->> 'type', answers -> (v_field ->> 'key'), answer_key -> (v_field ->> 'key')) then
        v_score := v_score + v_points;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('score', v_score, 'maxScore', v_max,
    'passed', case when v_pass is null then null else v_score * 100 >= v_pass * v_max end);
end;
$$;

revoke execute
  on function "better_supabase"."form_score"(jsonb, jsonb, jsonb)
  from public, anon, authenticated;

-- The definition without its correct answers, and the answer key they make
-- (field key to correct answer), as { definition, key }.
create or replace function "better_supabase"."form_answer_split" (
  definition jsonb
)
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select jsonb_build_object(
    'definition', jsonb_set(definition, '{steps}', coalesce((
      select jsonb_agg(jsonb_set(s.step, '{fields}', (
        select jsonb_agg(f.field - 'correct' order by f.ord)
        from jsonb_array_elements(s.step -> 'fields') with ordinality as f(field, ord))) order by s.ord)
      from jsonb_array_elements(definition -> 'steps') with ordinality as s(step, ord)), '[]'::jsonb)),
    'key', coalesce((
      select jsonb_object_agg(f.field ->> 'key', f.field -> 'correct')
      from jsonb_array_elements(definition -> 'steps') s(step)
      cross join lateral jsonb_array_elements(s.step -> 'fields') f(field)
      where f.field ? 'correct'), '{}'::jsonb))
$$;

revoke execute
  on function "better_supabase"."form_answer_split"(jsonb)
  from public, anon, authenticated;

-- A stored definition with its answer key put back, for the form's managers.
create or replace function "better_supabase"."form_answer_merge" (
  definition jsonb,
  answer_key jsonb
)
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select case when answer_key is null or answer_key = '{}'::jsonb then definition
  else jsonb_set(definition, '{steps}', coalesce((
    select jsonb_agg(jsonb_set(s.step, '{fields}', (
      select jsonb_agg(case when answer_key ? (f.field ->> 'key') then f.field || jsonb_build_object('correct', answer_key -> (f.field ->> 'key')) else f.field end order by f.ord)
      from jsonb_array_elements(s.step -> 'fields') with ordinality as f(field, ord))) order by s.ord)
    from jsonb_array_elements(definition -> 'steps') with ordinality as s(step, ord)), '[]'::jsonb))
  end
$$;

revoke execute
  on function "better_supabase"."form_answer_merge"(jsonb, jsonb)
  from public, anon, authenticated;

-- Creates a draft form. fields sets the extra columns by name.

create or replace function "better_supabase"."create_form" (
  tenant      uuid,
  key         text,
  title       text,
  description text  default null,
  fields      jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."forms"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_form.tenant, 'forms.manage'), false)) then
    raise exception 'not allowed to manage forms' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if create_form.key is null or create_form.key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'a form key is lowercase letters, digits, - and _, starting with a letter' using errcode = '22023', hint = 'FORM_KEY_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."forms" x where x."tenant_id" = create_form.tenant and x."key" = create_form.key) then
    raise exception 'a form with this key exists' using errcode = '23505', hint = 'FORM_KEY_TAKEN';
  end if;
  insert into "better_supabase"."forms" ("tenant_id", "key", "title", "description", "created_by")
  values (create_form.tenant, create_form.key, create_form.title, create_form.description, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event(
    'form.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key"),
    'forms/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form.created',
    category => 'configuration',
    target_type => 'form',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'status', v_row."status", 'currentVersionId', v_row."current_version_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."create_form"(uuid, text, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."create_form"(uuid, text, text, text, jsonb)
  to authenticated, service_role;

-- Changes the title, description, status or the extra columns in fields.
-- A form opens for submissions once it has a published version.

create or replace function "better_supabase"."update_form" (
  form_id     uuid,
  title       text  default null,
  description text  default null,
  status      text  default null,
  fields      jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."forms"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."forms" x where x."id" = update_form.form_id for update;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.read'), false)) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.manage'), false)) then
    raise exception 'not allowed to manage forms' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if update_form.status is not null and update_form.status not in ('open', 'closed', 'archived') then
    raise exception 'status is open, closed or archived' using errcode = '22023', hint = 'FORM_STATUS_INVALID';
  end if;
  if update_form.status = 'open' and v_row."current_version_id" is null then
    raise exception 'publish a version before opening the form' using errcode = '55000', hint = 'FORM_NOT_PUBLISHED';
  end if;
  update "better_supabase"."forms" x set
    "title" = coalesce(update_form.title, x."title"),
    "description" = coalesce(update_form.description, x."description"),
    "status" = coalesce(update_form.status, x."status"),
    "updated_at" = now()
  where x."id" = update_form.form_id
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'status', v_row."status", 'currentVersionId', v_row."current_version_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."update_form"(uuid, text, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."update_form"(uuid, text, text, text, jsonb)
  to authenticated, service_role;

-- Publishes a new version: checks the definition, copies custom fields in,
-- builds the version's JSON Schema and makes it current. A draft form opens.
create or replace function "better_supabase"."publish_form_version" (
  form_id    uuid,
  definition jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_form "better_supabase"."forms"%rowtype;
  v_resolved jsonb;
  v_split jsonb;
  v_number integer;
  v_row "better_supabase"."form_versions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_form from "better_supabase"."forms" x where x."id" = publish_form_version.form_id for update;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.read'), false)) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.manage'), false)) then
    raise exception 'not allowed to manage forms' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_form_publish"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using publish_form_version.form_id, publish_form_version.definition;
    end if;
  end;
  v_resolved := "better_supabase"."form_resolve"(v_form."tenant_id", publish_form_version.definition);
  v_split := "better_supabase"."form_answer_split"(v_resolved);
  if v_split -> 'key' <> '{}'::jsonb then
    v_resolved := v_split -> 'definition';
  end if;
  select coalesce(max(x."number"), 0) + 1 into v_number from "better_supabase"."form_versions" x where x."form_id" = v_form."id";
  insert into "better_supabase"."form_versions" ("tenant_id", "form_id", "number", "definition", "schema", "created_by")
  values (v_form."tenant_id", v_form."id", v_number, v_resolved, "better_supabase"."form_schema"(v_resolved), auth.uid())
  returning * into v_row;
  if v_split -> 'key' <> '{}'::jsonb then
    insert into "better_supabase"."form_answer_keys" ("version_id", "tenant_id", "answers")
    values (v_row."id", v_row."tenant_id", v_split -> 'key');
  end if;
  update "better_supabase"."forms" x set
    "current_version_id" = v_row."id",
    "status" = case when x."status" = 'draft' then 'open' else x."status" end,
    "updated_at" = now()
  where x."id" = v_form."id";
  perform "better_supabase".emit_event(
    'form_version.published',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'formId', v_row."form_id", 'number', v_row."number"),
    'forms/' || v_row."form_id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form_version.published',
    category => 'configuration',
    target_type => 'form',
    record_id => v_row."form_id"::text,
    target_label => v_form."title",
    summary => 'published version ' || v_row."number"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'formId', v_row."form_id", 'number', v_row."number")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_form_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'formId', v_row."form_id", 'number', v_row."number", 'definition', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.manage'), false)
        then "better_supabase"."form_answer_merge"(v_row."definition", (select a."answers" from "better_supabase"."form_answer_keys" a where a."version_id" = v_row."id"))
        else v_row."definition" end, 'schema', v_row."schema", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;

revoke execute on function "better_supabase"."publish_form_version"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."publish_form_version"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."get_form" (
  form_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."forms"%rowtype;
  v_version "better_supabase"."form_versions"%rowtype;
begin
  select * into v_row from "better_supabase"."forms" x where x."id" = get_form.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.read'), false)) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  select * into v_version from "better_supabase"."form_versions" x where x."id" = v_row."current_version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'status', v_row."status", 'currentVersionId', v_row."current_version_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('version', case when v_version."id" is null then null else jsonb_build_object('id', v_version."id", 'formId', v_version."form_id", 'number', v_version."number", 'definition', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_version."tenant_id", 'forms.manage'), false)
        then "better_supabase"."form_answer_merge"(v_version."definition", (select a."answers" from "better_supabase"."form_answer_keys" a where a."version_id" = v_version."id"))
        else v_version."definition" end, 'schema', v_version."schema", 'createdBy', v_version."created_by", 'createdAt', v_version."created_at") end);
end;
$$;

revoke execute on function "better_supabase"."get_form"(uuid) from public, anon;

grant execute on function "better_supabase"."get_form"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_form_version" (
  version_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_versions"%rowtype;
begin
  select * into v_row from "better_supabase"."form_versions" x where x."id" = get_form_version.version_id;
  if not found then
    raise exception 'form version not found' using errcode = 'P0002', hint = 'FORM_VERSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.read'), false)) then
    raise exception 'form version not found' using errcode = 'P0002', hint = 'FORM_VERSION_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'formId', v_row."form_id", 'number', v_row."number", 'definition', case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.manage'), false)
        then "better_supabase"."form_answer_merge"(v_row."definition", (select a."answers" from "better_supabase"."form_answer_keys" a where a."version_id" = v_row."id"))
        else v_row."definition" end, 'schema', v_row."schema", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;

revoke execute on function "better_supabase"."get_form_version"(uuid) from public, anon;

grant execute on function "better_supabase"."get_form_version"(uuid) to authenticated, service_role;

-- Newest first. filters is { status (a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_forms" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_forms.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_forms.tenant, 'forms.read'), false)) then
    raise exception 'not allowed to read forms' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'FORM_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title', 'key') then
    raise exception 'sort is one of createdAt, title, key' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (x."key", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."key" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'status', x."status", 'currentVersionId', x."current_version_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."key" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."forms" x
      where x."tenant_id" = list_forms.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."key" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."list_forms"(uuid, jsonb) from public, anon;

grant execute on function "better_supabase"."list_forms"(uuid, jsonb) to authenticated, service_role;

-- Newest first. Reviewers see every submission; others see their own.
-- filters is { formId, status, respondentId (each a value or a list), includeArchived, search
-- (a text match in the answers), sort (createdAt, submittedAt), direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 1077).
create or replace function "better_supabase"."page_form_submissions" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_form_submissions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_all boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_form_submissions.tenant, 'forms.review'), false);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'formId') then
      raise exception 'facet is one of status, formId' using errcode = '22023', hint = 'FORM_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'formId' then (x."form_id"::text)::text end) as v
      from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'submittedAt') then
    raise exception 'sort is one of createdAt, submittedAt' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'submittedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((coalesce(x."submitted_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (
          coalesce(x."submitted_at", timestamptz '-infinity') >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."submitted_at", timestamptz '-infinity') > (v_after ->> 0)::timestamptz)
            or (coalesce(x."submitted_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."submitted_at", timestamptz '-infinity') asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'submittedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((coalesce(x."submitted_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (coalesce(x."submitted_at", timestamptz '-infinity'), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."submitted_at", timestamptz '-infinity') desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (
      not (
        v_filters -> 'formId' is not null
        and jsonb_typeof(v_filters -> 'formId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'formId') = 'array'
          and jsonb_array_length(v_filters -> 'formId') = 0
        )
      )
      or x."form_id" = any((case
        when jsonb_typeof(v_filters -> 'formId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'formId'))
        else array[v_filters ->> 'formId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'respondentId' is not null
        and jsonb_typeof(v_filters -> 'respondentId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'respondentId') = 'array'
          and jsonb_array_length(v_filters -> 'respondentId') = 0
        )
      )
      or x."respondent_id" = any((case
        when jsonb_typeof(v_filters -> 'respondentId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'respondentId'))
        else array[v_filters ->> 'respondentId']
      end)::uuid[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."page_form_submissions"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."page_form_submissions"(uuid, jsonb)
  to authenticated, service_role;

-- Turns submission_id into a lead: a person of the contacts block (matched by
-- email, then phone, when config.dedupe is on), the company it works at, and,
-- with those blocks, a deal, an owner and a timeline entry. Returns the person
-- as { subjectType, subjectId }, or null when the answers name nobody. Only
-- definer functions of this module call it.
create or replace function "better_supabase"."form_submission_lead" (
  submission_id uuid,
  lead_config   jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_sub "better_supabase"."form_submissions"%rowtype;
  v_form "better_supabase"."forms"%rowtype;
  v_tenant uuid;
  v_email text;
  v_phone text;
  v_name text;
  v_company_name text;
  v_title text;
  v_notes text;
  v_person uuid;
  v_company uuid;
  v_deal uuid;
  v_owner uuid;
  v_pipeline uuid;
  v_stage uuid;
  v_matched boolean := false;
  v_source jsonb;
  v_lead jsonb;
  v_fill jsonb;
  v_pick jsonb;
  v_claims text;
begin
  select * into v_sub from "better_supabase"."form_submissions" x where x."id" = form_submission_lead.submission_id;
  select * into v_form from "better_supabase"."forms" x where x."id" = v_sub."form_id";
  v_tenant := v_sub."tenant_id";
  v_email := lower(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'email')), ''));
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    v_email := null;
  end if;
  v_phone := nullif(better_supabase.normalize_phone(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'phone')), ''), lead_config ->> 'region'), '');
  v_name := left(coalesce(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'name')), ''), nullif(concat_ws(' ', nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'givenName')), ''), nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'lastName')), '')), ''), v_email, v_phone), 300);
  v_company_name := left(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'company')), ''), 300);
  v_title := nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'title')), '');
  v_notes := nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'notes')), '');
  if v_name is null then
    return null;
  end if;
  v_source := jsonb_strip_nulls(jsonb_build_object('formId', v_form."id", 'formKey', v_form."key", 'submissionId', v_sub."id", 'at', now())) || coalesce(v_sub."attribution", '{}'::jsonb);
  v_lead := jsonb_strip_nulls(jsonb_build_object('name', v_name, 'email', v_email, 'phone', v_phone, 'company', v_company_name, 'title', v_title, 'notes', v_notes, 'source', v_source));
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_form_submission_convert"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using form_submission_lead.submission_id, v_lead;
    end if;
  end;
  v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  if coalesce((lead_config ->> 'dedupe')::boolean, true) then
    if v_email is not null then
      select x."id" into v_person from "better_supabase"."people" x
      where x."tenant_id" = v_tenant and x."email" = v_email and x."archived_at" is null and x."merged_into" is null
      limit 1;
    end if;
    if v_person is null and v_phone is not null then
      select x."id" into v_person from "better_supabase"."people" x
      where x."tenant_id" = v_tenant and x."phone" = v_phone and x."archived_at" is null and x."merged_into" is null
      order by x."created_at", x."id"
      limit 1;
    end if;
  end if;
  v_matched := v_person is not null;
  if v_person is null then
    -- Without dedupe a second person never takes an email another one has.
    v_person := ("better_supabase"."upsert_person"(v_tenant, null, jsonb_strip_nulls(jsonb_build_object(
      'name', v_name,
      'email', case when not exists (
        select 1 from "better_supabase"."people" y where y."tenant_id" = v_tenant and y."email" = v_email and y."archived_at" is null) then v_email end, 'phone', v_phone, 'title', v_title, 'lifecycle', lead_config ->> 'lifecycle'))) ->> 'id')::uuid;
  else
    -- A known person keeps what it has; the lead fills only its blanks.
    select jsonb_strip_nulls(jsonb_build_object(
        'email', case when x."email" is null and not exists (
          select 1 from "better_supabase"."people" y where y."tenant_id" = v_tenant and y."email" = v_email and y."archived_at" is null) then v_email end,
        'phone', case when x."phone" is null then v_phone end,
        'title', case when x."title" is null then v_title end))
    into v_fill
    from "better_supabase"."people" x where x."id" = v_person;
    if v_fill <> '{}'::jsonb then
      perform "better_supabase"."upsert_person"(v_tenant, v_person, v_fill);
    end if;
  end if;
  update "better_supabase"."people" x set "metadata" = coalesce(x."metadata", '{}'::jsonb) || jsonb_build_object('lastLeadSource', v_source)
    || case when coalesce(x."metadata" ? 'leadSource', false) then '{}'::jsonb else jsonb_build_object('leadSource', v_source) end
  where x."id" = v_person;
  if v_company_name is not null then
    select x."id" into v_company from "better_supabase"."companies" x
    where x."tenant_id" = v_tenant and lower(x."name") = lower(v_company_name)
      and x."archived_at" is null and x."merged_into" is null
    order by x."created_at", x."id"
    limit 1;
    if v_company is null and v_email is not null then
      select x."id" into v_company from "better_supabase"."companies" x
      where x."tenant_id" = v_tenant and x."domain" = split_part(v_email, '@', 2)
        and x."archived_at" is null and x."merged_into" is null
      limit 1;
    end if;
    if v_company is null then
      v_company := ("better_supabase"."upsert_company"(v_tenant, null, jsonb_build_object('name', v_company_name)) ->> 'id')::uuid;
    end if;
    if not exists (select 1 from "better_supabase"."company_people" x where x."company_id" = v_company and x."person_id" = v_person) then
      perform "better_supabase"."set_company_person"(v_company, v_person, null,
        not exists (select 1 from "better_supabase"."company_people" x where x."company_id" = v_company and x."is_primary"));
    end if;
  end if;
  if coalesce((lead_config ->> 'assign')::boolean, true) then
    select x."owner_id" into v_owner from "better_supabase"."people" x where x."id" = v_person;
    if v_owner is null then
      v_pick := "better_supabase"."assign_subject"(v_tenant, 'person', v_person::text, (select to_jsonb(x) from "better_supabase"."people" x where x."id" = v_person));
      v_owner := case when pg_input_is_valid(coalesce(v_pick ->> 'userId', ''), 'uuid') then (v_pick ->> 'userId')::uuid end;
      if v_owner is not null then
        perform "better_supabase"."upsert_person"(v_tenant, v_person, jsonb_build_object('ownerId', v_owner));
      end if;
    end if;
  else
    select x."owner_id" into v_owner from "better_supabase"."people" x where x."id" = v_person;
  end if;
  if jsonb_typeof(lead_config -> 'deal') = 'object' then
    if lead_config -> 'deal' ? 'pipeline' then
      select x."id" into v_pipeline from "better_supabase"."pipelines" x
      where x."tenant_id" = v_tenant and x."subject_type" = 'deal' and x."scope_id" is null
        and x."key" = lead_config -> 'deal' ->> 'pipeline' and x."archived_at" is null;
    end if;
    if v_pipeline is not null and lead_config -> 'deal' ? 'stage' then
      select x."id" into v_stage from "better_supabase"."pipeline_stages" x
      where x."pipeline_id" = v_pipeline and x."key" = lead_config -> 'deal' ->> 'stage' and x."archived_at" is null;
    end if;
    select x."id" into v_deal from "better_supabase"."deals" x
    join "better_supabase"."deal_contacts" c on c."deal_id" = x."id"
    where x."tenant_id" = v_tenant and c."contact_type" = 'person' and c."contact_id" = v_person::text
      and x."outcome" = 'open' and x."archived_at" is null
      and (v_pipeline is null or x."pipeline_id" = v_pipeline)
    order by x."created_at" desc
    limit 1;
    if v_deal is null then
      v_deal := ("better_supabase"."create_deal"(v_tenant, jsonb_strip_nulls(jsonb_build_object(
        'name', left(replace(replace(replace(coalesce(lead_config -> 'deal' ->> 'name', '{company}'), '{name}', v_name), '{company}', coalesce(v_company_name, v_name)), '{form}', v_form."title"), 300),
        'closeOn', current_date + coalesce((lead_config -> 'deal' ->> 'closeInDays')::integer, 30),
        'currency', lead_config -> 'deal' ->> 'currency',
        'company', case when v_company is null then null else jsonb_build_object('type', 'company', 'id', v_company::text) end,
        'ownerId', v_owner,
        'pipelineId', v_pipeline,
        'stageId', v_stage,
        'note', v_notes, 'source', 'form:' || v_form."key")),
        jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person::text, 'primary', true))) ->> 'id')::uuid;
    end if;
  end if;
  if jsonb_typeof(lead_config -> 'activity') = 'string' then
    perform "better_supabase"."log_activity"(v_tenant, jsonb_strip_nulls(jsonb_build_object(
      'type', lead_config ->> 'activity',
      'title', left('Form: ' || v_form."title", 500),
      'body', concat_ws(E'\n\n', v_notes,
        (select string_agg(a.key || ': ' || a.value, E'\n' order by a.key) from jsonb_each_text(v_sub."answers") a),
        (select string_agg(a.key || ': ' || a.value, E'\n' order by a.key) from jsonb_each_text(v_source - 'at') a)),
      'ownerId', v_owner,
      'doneAt', now())),
      jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person::text))
        || case when v_deal is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', 'deal', 'id', v_deal::text)) end
        || case when v_company is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', 'company', 'id', v_company::text)) end);
  end if;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform "better_supabase".emit_event(
    'form_submission.converted',
    jsonb_build_object('organizationId', v_tenant, 'subjectType', 'person', 'subjectId', v_person::text, 'id', v_sub."id", 'formId', v_sub."form_id", 'personId', v_person, 'companyId', v_company, 'dealId', v_deal, 'matched', v_matched),
    'form-submissions/' || v_sub."id"::text,
    (v_tenant)::text,
    null,
    'better-supabase/forms'
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_form_submission_convert"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using form_submission_lead.submission_id, v_person;
    end if;
  end;
  return jsonb_build_object('subjectType', 'person', 'subjectId', v_person::text);
end;
$$;

revoke execute
  on function "better_supabase"."form_submission_lead"(uuid, jsonb)
  from public, anon, authenticated;

-- Writes a submission against the form's current version, validating the
-- answers unless it is a draft. Only definer functions of this module call it.

create or replace function "better_supabase"."form_submission_save" (
  form_id       uuid,
  answers       jsonb,
  subject_type  text,
  subject_id    text,
  respondent    uuid,
  source        text,
  draft         boolean,
  submission_id uuid,
  attribution   jsonb   default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_form "better_supabase"."forms"%rowtype;
  v_schema jsonb;
  v_definition jsonb;
  v_grade jsonb;
  v_limit integer;
  v_errors text[];
  v_row "better_supabase"."form_submissions"%rowtype;
  v_link jsonb;
begin
  select * into v_form from "better_supabase"."forms" x where x."id" = form_submission_save.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if v_form."status" <> 'open' then
    raise exception 'this form isn''t taking submissions' using errcode = '55000', hint = 'FORM_CLOSED';
  end if;
  if jsonb_typeof(form_submission_save.answers) is distinct from 'object' then
    raise exception 'answers must be an object' using errcode = '22023', hint = 'FORM_ANSWERS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_form_submission"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using form_submission_save.form_id, form_submission_save.answers;
    end if;
  end;
  if not form_submission_save.draft then
    select x."schema", x."definition" into v_schema, v_definition from "better_supabase"."form_versions" x where x."id" = v_form."current_version_id";
    v_errors := extensions.jsonschema_validation_errors(v_schema::json, form_submission_save.answers::json);
    if cardinality(v_errors) > 0 then
      raise exception '%.answers does not match its JSON Schema: %', 'form_submissions', array_to_string(v_errors, '; ')
      using errcode = '23514', column = 'answers', detail = to_jsonb(v_errors)::text, hint = 'JSON_SCHEMA_INVALID';
    end if;
    v_grade := "better_supabase"."form_score"(v_definition, (select a."answers" from "better_supabase"."form_answer_keys" a where a."version_id" = v_form."current_version_id"), form_submission_save.answers);
  end if;
  v_limit := (v_definition ->> 'timeLimit')::integer;
  if v_limit is not null and form_submission_save.submission_id is null then
    raise exception 'this form is timed: start it before submitting' using errcode = '55000', hint = 'FORM_TIME_NOT_STARTED';
  end if;
  if form_submission_save.submission_id is not null then
    select * into v_row from "better_supabase"."form_submissions" x where x."id" = form_submission_save.submission_id for update;
    if not found or v_row."form_id" <> form_submission_save.form_id or v_row."respondent_id" is distinct from form_submission_save.respondent then
      raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
    end if;
    if v_row."status" <> 'draft' then
      raise exception 'only a draft submission can change' using errcode = '55000', hint = 'FORM_SUBMISSION_LOCKED';
    end if;
    if v_limit is not null and now() > v_row."created_at" + make_interval(secs => v_limit + 5) then
      raise exception 'the time limit of this form has passed' using errcode = '55000', hint = 'FORM_TIME_EXPIRED';
    end if;
    update "better_supabase"."form_submissions" x set
      "version_id" = v_form."current_version_id",
      "answers" = form_submission_save.answers,
      "status" = case when form_submission_save.draft then 'draft' else 'submitted' end,
      "submitted_at" = case when form_submission_save.draft then null else now() end,
      "subject_type" = coalesce(form_submission_save.subject_type, x."subject_type"),
      "subject_id" = coalesce(form_submission_save.subject_id, x."subject_id"),
      "attribution" = coalesce(form_submission_save.attribution, x."attribution"),
      "score" = (v_grade ->> 'score')::numeric,
      "max_score" = (v_grade ->> 'maxScore')::numeric,
      "passed" = (v_grade ->> 'passed')::boolean,
      "updated_at" = now()
    where x."id" = form_submission_save.submission_id
    returning * into v_row;
  else
    insert into "better_supabase"."form_submissions" ("tenant_id", "form_id", "version_id", "subject_type", "subject_id", "respondent_id", "answers", "status", "source", "submitted_at", "score", "max_score", "passed", "attribution")
    values (v_form."tenant_id", v_form."id", v_form."current_version_id", form_submission_save.subject_type, form_submission_save.subject_id, form_submission_save.respondent, form_submission_save.answers,
      case when form_submission_save.draft then 'draft' else 'submitted' end, form_submission_save.source,
      case when form_submission_save.draft then null else now() end, (v_grade ->> 'score')::numeric, (v_grade ->> 'maxScore')::numeric, (v_grade ->> 'passed')::boolean, form_submission_save.attribution)
    returning * into v_row;
  end if;
  if not form_submission_save.draft then
    if v_row."subject_type" is null then
      case v_form."key"

        when 'contact' then v_link := "better_supabase"."form_submission_lead"(v_row."id", '{"fields":{"name":"name","email":"email","phone":"phone","company":"company","notes":"message"},"lifecycle":"lead","region":"NL","dedupe":true,"deal":{"pipeline":"sales","stage":"qualified","name":"{company}: website lead"},"assign":true,"activity":"note"}'::jsonb);
        else v_link := null;
      end case;
      if v_link ->> 'subjectType' is not null and v_link ->> 'subjectId' is not null then
        update "better_supabase"."form_submissions" x
          set "subject_type" = v_link ->> 'subjectType', "subject_id" = v_link ->> 'subjectId'
          where x."id" = v_row."id"
          returning * into v_row;
      end if;
    end if;
    perform "better_supabase".emit_event(
    'form_submission.submitted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'source', v_row."source", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed"),
    'form-submissions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_form_submission"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$$;

revoke execute
  on function
    "better_supabase"."form_submission_save"(uuid, jsonb, text, text, uuid, text, boolean, uuid,
    jsonb)
  from public, anon, authenticated;

-- Submits answers as the caller, or saves them as a draft to finish later
-- (submission_id continues one). A subject links the submission to a record
-- the caller can read.
create or replace function "better_supabase"."submit_form" (
  form_id       uuid,
  answers       jsonb,
  subject_type  text    default null,
  subject_id    text    default null,
  submission_id uuid    default null,
  draft         boolean default false
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."forms" x where x."id" = submit_form.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'forms.read'), false) or coalesce(better_supabase.can('tenant', v_tenant, 'forms.submit'), false))) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (auth.uid() is not null and coalesce(better_supabase.can('tenant', v_tenant, 'forms.submit'), false))) then
    raise exception 'not allowed to submit this form' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if (submit_form.subject_type is null) <> (submit_form.subject_id is null) then
    raise exception 'pass both subject_type and subject_id, or neither' using errcode = '22023', hint = 'FORM_SUBJECT_INVALID';
  end if;
  if submit_form.subject_type is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or case submit_form.subject_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (submit_form.subject_id)::uuid and s."organization_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant and (coalesce(better_supabase.can('tenant', v_tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (submit_form.subject_id)::uuid and s."id" = v_tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (submit_form.subject_id)::uuid and s."tenant_id" = v_tenant) and coalesce(better_supabase.can('tenant', v_tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (submit_form.subject_id)::uuid and s."organization_id" = v_tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (submit_form.subject_id)::uuid and s."organization_id" = v_tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (submit_form.subject_id)::uuid and s."organization_id" = v_tenant)
    else false
  end) then
    raise exception 'not allowed to link this record' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  return "better_supabase"."form_submission_save"(submit_form.form_id, submit_form.answers, submit_form.subject_type, submit_form.subject_id, auth.uid(),
    case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then 'service' else 'member' end, coalesce(submit_form.draft, false), submit_form.submission_id);
end;
$$;

revoke execute
  on function "better_supabase"."submit_form"(uuid, jsonb, text, text, uuid, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."submit_form"(uuid, jsonb, text, text, uuid, boolean)
  to authenticated, service_role;

-- The open form a public link (a share link to subject type 'form' with
-- role 'respond') points at, with its current version.
create or replace function "better_supabase"."get_public_form" (
  token text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_form_id uuid;
  v_row "better_supabase"."forms"%rowtype;
  v_version "better_supabase"."form_versions"%rowtype;
begin
  select x."id" into v_form_id
  from "better_supabase"."share_links" k
  join "better_supabase"."forms" x on x."id" = better_supabase.try_column_type(k."subject_id", (null::"better_supabase"."forms")."id") and x."tenant_id" = k."tenant_id"
  where k."token_hash" = encode(extensions.digest(convert_to(get_public_form.token, 'utf8'), 'sha256'), 'hex')
    and k."subject_type" = 'form'
    and k."revoked_at" is null
    and (k."expires_at" is null or k."expires_at" > now())
    and (k."max_uses" is null or k."use_count" < k."max_uses")
    and k."password_hash" is null
    and k."role" = 'respond';
  if v_form_id is null then
    raise exception 'this form link isn''t valid' using errcode = 'P0002', hint = 'FORM_LINK_INVALID';
  end if;
  select * into v_row from "better_supabase"."forms" x where x."id" = v_form_id;
  if v_row."status" <> 'open' then
    raise exception 'this form isn''t taking submissions' using errcode = '55000', hint = 'FORM_CLOSED';
  end if;
  select * into v_version from "better_supabase"."form_versions" x where x."id" = v_row."current_version_id";
  return jsonb_build_object('id', v_row."id", 'title', v_row."title", 'description', v_row."description", 'version', jsonb_build_object('id', v_version."id", 'formId', v_version."form_id", 'number', v_version."number", 'definition', v_version."definition", 'schema', v_version."schema", 'createdBy', v_version."created_by", 'createdAt', v_version."created_at") - 'createdBy');
end;
$$;

revoke all on function "better_supabase"."get_public_form"(text) from public;

grant execute
  on function "better_supabase"."get_public_form"(text)
  to anon, authenticated, service_role;

-- Submits answers through a public link. Each caller (the user, else the
-- right-most x-forwarded-for hop) gets options.publicLimit submissions per
-- form when the rate-limit module is installed, and before_public_form_submission
-- receives the bot-check token to refuse it. attribution keeps the visit's
-- UTM parameters, click ids, referrer and landing page, at most 500
-- characters each; other keys are dropped.

create or replace function "better_supabase"."submit_public_form" (
  token         text,
  answers       jsonb,
  bot_token     text  default null,
  submission_id uuid  default null,
  attribution   jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_form_id uuid;
  v_headers jsonb;
  v_caller text;
  v_allowed boolean;
  v_retry integer;
  v_result jsonb;
begin
  select x."id" into v_form_id
  from "better_supabase"."share_links" k
  join "better_supabase"."forms" x on x."id" = better_supabase.try_column_type(k."subject_id", (null::"better_supabase"."forms")."id") and x."tenant_id" = k."tenant_id"
  where k."token_hash" = encode(extensions.digest(convert_to(submit_public_form.token, 'utf8'), 'sha256'), 'hex')
    and k."subject_type" = 'form'
    and k."revoked_at" is null
    and (k."expires_at" is null or k."expires_at" > now())
    and (k."max_uses" is null or k."use_count" < k."max_uses")
    and k."password_hash" is null
    and k."role" = 'respond';
  if v_form_id is null then
    raise exception 'this form link isn''t valid' using errcode = 'P0002', hint = 'FORM_LINK_INVALID';
  end if;
  v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
  v_caller := coalesce(auth.uid()::text, 'ip:' || coalesce(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 'unknown'));
  select h.allowed, h.retry_after into v_allowed, v_retry
    from "better_supabase"."hit_rate_limit"('forms:' || v_form_id::text, v_caller, 20, 'PT1H'::interval) h;
  if not v_allowed then
    raise sqlstate 'PGRST' using
      message = json_build_object(
        'code', 'BS429',
        'message', 'Rate limit for this form exceeded: 20 submissions per PT1H',
        'details', format('Retry after %s seconds.', v_retry),
        'hint', null
      )::text,
      detail = json_build_object(
        'status', 429,
        'status_text', 'Too Many Requests',
        'headers', json_build_object('Retry-After', v_retry::text)
      )::text;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_public_form_submission"(uuid, jsonb, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb, $3::text)', v_hook::oid::regproc)
        using v_form_id, submit_public_form.answers, submit_public_form.bot_token;
    end if;
  end;
  v_result := "better_supabase"."form_submission_save"(v_form_id, submit_public_form.answers, null, null, auth.uid(), 'public', false, submit_public_form.submission_id,
    (select jsonb_object_agg(a.key, left(a.value, 500))
     from jsonb_each_text(case when jsonb_typeof(submit_public_form.attribution) = 'object' then submit_public_form.attribution else '{}'::jsonb end) a
     where a.key in ('utmSource', 'utmMedium', 'utmCampaign', 'utmTerm', 'utmContent', 'gclid', 'fbclid', 'referrer', 'landingPage') and nullif(btrim(a.value), '') is not null));
  return jsonb_build_object('id', v_result -> 'id', 'status', v_result -> 'status', 'submittedAt', v_result -> 'submittedAt');
end;
$$;

revoke all
  on function "better_supabase"."submit_public_form"(text, jsonb, text, uuid, jsonb)
  from public;

grant execute
  on function "better_supabase"."submit_public_form"(text, jsonb, text, uuid, jsonb)
  to anon, authenticated, service_role;

-- Starts a public respondent's attempt: saves an empty draft and returns its
-- id, when it started and the form's time limit in seconds (null when the
-- form is untimed). A timed form takes a submission only from such a draft,
-- through submit_public_form's submission_id, within the limit. Counts
-- against the same rate limit as a submission.
create or replace function "better_supabase"."start_public_form" (
  token text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_form_id uuid;
  v_headers jsonb;
  v_caller text;
  v_allowed boolean;
  v_retry integer;
  v_result jsonb;
  v_definition jsonb;
begin
  select x."id" into v_form_id
  from "better_supabase"."share_links" k
  join "better_supabase"."forms" x on x."id" = better_supabase.try_column_type(k."subject_id", (null::"better_supabase"."forms")."id") and x."tenant_id" = k."tenant_id"
  where k."token_hash" = encode(extensions.digest(convert_to(start_public_form.token, 'utf8'), 'sha256'), 'hex')
    and k."subject_type" = 'form'
    and k."revoked_at" is null
    and (k."expires_at" is null or k."expires_at" > now())
    and (k."max_uses" is null or k."use_count" < k."max_uses")
    and k."password_hash" is null
    and k."role" = 'respond';
  if v_form_id is null then
    raise exception 'this form link isn''t valid' using errcode = 'P0002', hint = 'FORM_LINK_INVALID';
  end if;
  v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
  v_caller := coalesce(auth.uid()::text, 'ip:' || coalesce(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 'unknown'));
  select h.allowed, h.retry_after into v_allowed, v_retry
    from "better_supabase"."hit_rate_limit"('forms:' || v_form_id::text, v_caller, 20, 'PT1H'::interval) h;
  if not v_allowed then
    raise sqlstate 'PGRST' using
      message = json_build_object(
        'code', 'BS429',
        'message', 'Rate limit for this form exceeded: 20 submissions per PT1H',
        'details', format('Retry after %s seconds.', v_retry),
        'hint', null
      )::text,
      detail = json_build_object(
        'status', 429,
        'status_text', 'Too Many Requests',
        'headers', json_build_object('Retry-After', v_retry::text)
      )::text;
  end if;
  v_result := "better_supabase"."form_submission_save"(v_form_id, '{}'::jsonb, null, null, auth.uid(), 'public', true, null);
  select x."definition" into v_definition from "better_supabase"."form_versions" x
  where x."id" = (select y."current_version_id" from "better_supabase"."forms" y where y."id" = v_form_id);
  return jsonb_build_object('id', v_result -> 'id', 'startedAt', v_result -> 'createdAt', 'timeLimit', v_definition -> 'timeLimit');
end;
$$;

revoke all on function "better_supabase"."start_public_form"(text) from public;

grant execute
  on function "better_supabase"."start_public_form"(text)
  to anon, authenticated, service_role;

create or replace function "better_supabase"."get_form_submission" (
  submission_id uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = get_form_submission.submission_id;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."respondent_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$$;

revoke execute on function "better_supabase"."get_form_submission"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_form_submission"(uuid)
  to authenticated, service_role;

-- Newest first; before and before_id (the last row's createdAt and id) page
-- back. Reviewers see every submission; others see their own.
-- Archived submissions stay out unless include_archived is true.

create or replace function "better_supabase"."list_form_submissions" (
  form_id          uuid,
  status           text        default null,
  page_size        integer     default 50,
  before           timestamptz default null,
  include_archived boolean     default false,
  before_id        uuid        default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
  v_all boolean;
  v_rows jsonb;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."forms" x where x."id" = list_form_submissions.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  v_all := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'forms.review'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'formId', r."form_id", 'versionId', r."version_id", 'subjectType', r."subject_type", 'subjectId', r."subject_id", 'respondentId', r."respondent_id", 'answers', r."answers", 'status', r."status", 'source', r."source", 'reviewedBy', r."reviewed_by", 'reviewedAt', r."reviewed_at", 'archivedAt', r."archived_at", 'createdAt', r."created_at", 'submittedAt', r."submitted_at", 'updatedAt', r."updated_at", 'score', r."score", 'maxScore', r."max_score", 'passed', r."passed", 'attribution', r."attribution") order by r."created_at" desc, r."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."form_submissions" x
    where x."form_id" = list_form_submissions.form_id
      and (v_all or x."respondent_id" = auth.uid())
      and (list_form_submissions.status is null or x."status"::text = list_form_submissions.status)
      and (list_form_submissions.before is null or (x."created_at", x."id") < (list_form_submissions.before, coalesce(list_form_submissions.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (coalesce(list_form_submissions.include_archived, false) or x."archived_at" is null)
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_form_submissions.page_size, 50), 1), 200)
  ) r;
  return v_rows;
end;
$$;

revoke execute
  on function
    "better_supabase"."list_form_submissions"(uuid, text, integer, timestamptz, boolean, uuid)
  from public, anon;

grant execute
  on function
    "better_supabase"."list_form_submissions"(uuid, text, integer, timestamptz, boolean, uuid)
  to authenticated, service_role;

-- The Net Promoter Score of an nps field (the current version's first one by
-- default) over the submitted and accepted answers between since and until,
-- with a row per day, week, month, quarter or year (UTC) when bucket is set.
create or replace function "better_supabase"."form_nps" (
  form_id uuid,
  field   text        default null,
  since   timestamptz default null,
  until   timestamptz default null,
  bucket  text        default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_form "better_supabase"."forms"%rowtype;
  v_field text := form_nps.field;
  v_total jsonb;
  v_periods jsonb;
begin
  select * into v_form from "better_supabase"."forms" x where x."id" = form_nps.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.read'), false)) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to read this form''s results' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if form_nps.bucket is not null and form_nps.bucket not in ('day', 'week', 'month', 'quarter', 'year') then
    raise exception 'bucket is day, week, month, quarter, year' using errcode = '22023', hint = 'FORM_NPS_BUCKET_INVALID';
  end if;
  if v_field is null then
    select q.field ->> 'key' into v_field
    from "better_supabase"."form_versions" x
    cross join lateral jsonb_array_elements(x."definition" -> 'steps') with ordinality as p(step, step_ord)
    cross join lateral jsonb_array_elements(p.step -> 'fields') with ordinality as q(field, field_ord)
    where x."id" = v_form."current_version_id" and q.field ->> 'type' = 'nps'
    order by p.step_ord, q.field_ord
    limit 1;
    if v_field is null then
      raise exception 'the form has no nps field' using errcode = '22023', hint = 'FORM_NPS_FIELD_MISSING';
    end if;
  end if;
  with answered as (
    select r.answer, r.answered_at from (
      select case when jsonb_typeof(x."answers" -> v_field) = 'number' then (x."answers" ->> v_field)::numeric end as answer,
        x."submitted_at" as answered_at
      from "better_supabase"."form_submissions" x
      where x."form_id" = form_nps.form_id
        and x."status" in ('submitted', 'accepted')
        and x."archived_at" is null
        and (form_nps.since is null or x."submitted_at" >= form_nps.since)
        and (form_nps.until is null or x."submitted_at" < form_nps.until)
    ) r
    where r.answer between 0 and 10
  )
  select jsonb_build_object('responses', count(*), 'promoters', count(*) filter (where a.answer >= 9), 'passives', count(*) filter (where a.answer >= 7 and a.answer < 9), 'detractors', count(*) filter (where a.answer < 7), 'score', case when count(*) = 0 then null else round((count(*) filter (where a.answer >= 9) - count(*) filter (where a.answer < 7)) * 100.0 / count(*), 1) end),
    case when form_nps.bucket is null then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object('start', g.start) || g.counts order by g.start)
      from (
        select date_trunc(form_nps.bucket, b.answered_at, 'UTC') as start, jsonb_build_object('responses', count(*), 'promoters', count(*) filter (where b.answer >= 9), 'passives', count(*) filter (where b.answer >= 7 and b.answer < 9), 'detractors', count(*) filter (where b.answer < 7), 'score', case when count(*) = 0 then null else round((count(*) filter (where b.answer >= 9) - count(*) filter (where b.answer < 7)) * 100.0 / count(*), 1) end) as counts
        from answered b
        group by 1
      ) g), '[]'::jsonb) end
  into v_total, v_periods
  from answered a;
  return jsonb_build_object('field', v_field) || v_total || jsonb_build_object('periods', v_periods);
end;
$$;

revoke execute
  on function "better_supabase"."form_nps"(uuid, text, timestamptz, timestamptz, text)
  from public, anon;

grant execute
  on function "better_supabase"."form_nps"(uuid, text, timestamptz, timestamptz, text)
  to authenticated, service_role;

-- The survey results of the form's current version over the submitted and
-- accepted answers between since and until: { submissions, passed,
-- averagePercent, fields: [{ key, label, type, responses, counts?, rows?,
-- average?, min?, max? }] }. Choice fields count each value, multi fields each
-- chosen value, matrix fields the chosen column per row, and numeric fields add
-- an average, a minimum and a maximum. Needs forms.review.
create or replace function "better_supabase"."form_results" (
  form_id uuid,
  since   timestamptz default null,
  until   timestamptz default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_form "better_supabase"."forms"%rowtype;
  v_result jsonb;
begin
  select * into v_form from "better_supabase"."forms" x where x."id" = form_results.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.read'), false)) then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_form."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to read this form''s results' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  with sub as (
    select x."answers" as a, x."score" as score, x."max_score" as max_score, x."passed" as passed
    from "better_supabase"."form_submissions" x
    where x."form_id" = form_results.form_id
      and x."status" in ('submitted', 'accepted')
      and x."archived_at" is null
      and (form_results.since is null or x."submitted_at" >= form_results.since)
      and (form_results.until is null or x."submitted_at" < form_results.until)
  ), fields as (
    select q.field, p.step_ord, q.field_ord
    from "better_supabase"."form_versions" x
    cross join lateral jsonb_array_elements(x."definition" -> 'steps') with ordinality as p(step, step_ord)
    cross join lateral jsonb_array_elements(p.step -> 'fields') with ordinality as q(field, field_ord)
    where x."id" = v_form."current_version_id"
  )
  select jsonb_build_object(
    'submissions', (select count(*) from sub),
    'passed', (select count(*) filter (where sub.passed) from sub),
    'averagePercent', (select round(avg(sub.score * 100.0 / nullif(sub.max_score, 0)), 1) from sub),
    'fields', coalesce((
      select jsonb_agg(jsonb_build_object('key', kt.k, 'label', f.field -> 'label', 'type', kt.t,
        'responses', (select count(*) from sub where sub.a -> kt.k is not null
          and sub.a -> kt.k not in ('null'::jsonb, '""'::jsonb, '[]'::jsonb, '{}'::jsonb)))
        || case
          when kt.t in ('option', 'bool', 'scale', 'nps') then jsonb_build_object('counts', (
            select coalesce(jsonb_object_agg(c.v, c.n), '{}'::jsonb)
            from (select sub.a ->> kt.k as v, count(*) as n from sub
              where jsonb_typeof(sub.a -> kt.k) in ('string', 'number', 'boolean') group by 1) c))
          when kt.t = 'multi' then jsonb_build_object('counts', (
            select coalesce(jsonb_object_agg(c.v, c.n), '{}'::jsonb)
            from (select e.value as v, count(*) as n from sub
              cross join lateral jsonb_array_elements_text(case when jsonb_typeof(sub.a -> kt.k) = 'array' then sub.a -> kt.k else '[]'::jsonb end) as e(value)
              group by 1) c))
          when kt.t = 'matrix' then jsonb_build_object('rows', (
            select coalesce(jsonb_object_agg(r.row_value, r.columns), '{}'::jsonb)
            from (select c.row_value, jsonb_object_agg(c.column_value, c.n) as columns
              from (select e.key as row_value, e.value as column_value, count(*) as n from sub
                cross join lateral jsonb_each_text(case when jsonb_typeof(sub.a -> kt.k) = 'object' then sub.a -> kt.k else '{}'::jsonb end) as e(key, value)
                group by 1, 2) c
              group by c.row_value) r))
          else '{}'::jsonb end
        || case when kt.t in ('number', 'integer', 'scale', 'nps') then (
          select jsonb_build_object('average', round(avg(z.n), 2), 'min', min(z.n), 'max', max(z.n))
          from (select (sub.a ->> kt.k)::numeric as n from sub where jsonb_typeof(sub.a -> kt.k) = 'number') z)
          else '{}'::jsonb end
        order by f.step_ord, f.field_ord)
      from fields f
      cross join lateral (select f.field ->> 'key' as k, f.field ->> 'type' as t) kt), '[]'::jsonb))
  into v_result;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."form_results"(uuid, timestamptz, timestamptz)
  from public, anon;

grant execute
  on function "better_supabase"."form_results"(uuid, timestamptz, timestamptz)
  to authenticated, service_role;

-- @bsb-human-only
create or replace function "better_supabase"."review_form_submission" (
  submission_id uuid,
  status        text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = review_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to review submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if review_form_submission.status is null or review_form_submission.status not in ('submitted', 'accepted', 'rejected') then
    raise exception 'status is submitted, accepted or rejected' using errcode = '22023', hint = 'FORM_STATUS_INVALID';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft isn''t submitted yet' using errcode = '55000', hint = 'FORM_SUBMISSION_DRAFT';
  end if;
  update "better_supabase"."form_submissions" x set
    "status" = review_form_submission.status,
    "reviewed_by" = auth.uid(),
    "reviewed_at" = now(),
    "updated_at" = now()
  where x."id" = review_form_submission.submission_id
  returning * into v_row;
  perform "better_supabase".emit_event(
    'form_submission.reviewed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'status', v_row."status"),
    'form-submissions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form_submission.reviewed',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$$;

revoke execute on function "better_supabase"."review_form_submission"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."review_form_submission"(uuid, text)
  to authenticated, service_role;

-- Archives a submission: it leaves list_form_submissions and form_nps and keeps its answers, score and review.
create or replace function "better_supabase"."archive_form_submission" (
  submission_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = archive_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to archive submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft isn''t submitted yet' using errcode = '55000', hint = 'FORM_SUBMISSION_DRAFT';
  end if;
  update "better_supabase"."form_submissions" x set
    "archived_at" = now(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'form_submission.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id"),
    'form-submissions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form_submission.archived',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$$;

revoke execute on function "better_supabase"."archive_form_submission"(uuid) from public, anon;

grant execute
  on function "better_supabase"."archive_form_submission"(uuid)
  to authenticated, service_role;

-- Restores an archived submission to the lists.
create or replace function "better_supabase"."restore_form_submission" (
  submission_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = restore_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to restore submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
  end if;
  update "better_supabase"."form_submissions" x set
    "archived_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'form_submission.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id"),
    'form-submissions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form_submission.restored',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$$;

revoke execute on function "better_supabase"."restore_form_submission"(uuid) from public, anon;

grant execute
  on function "better_supabase"."restore_form_submission"(uuid)
  to authenticated, service_role;

-- Removes a submission for good: a reviewer (or the key set as
-- permissions.purge) any submission, a respondent their own draft. Archive
-- keeps the row.

create or replace function "better_supabase"."purge_form_submission" (
  submission_id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = purge_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)
    or (coalesce(v_row."respondent_id" = auth.uid(), false) and v_row."status" = 'draft')) then
    raise exception 'not allowed to purge this submission' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  delete from "better_supabase"."form_submissions" x where x."id" = purge_form_submission.submission_id;
  perform "better_supabase".emit_event(
    'form_submission.purged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id"),
    'form-submissions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/forms'
  );
  perform better_supabase.audit_event(
    event_type => 'form_submission.purged',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id")
  );
  return true;
end;
$$;

revoke execute on function "better_supabase"."purge_form_submission"(uuid) from public, anon;

grant execute
  on function "better_supabase"."purge_form_submission"(uuid)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."forms"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."forms"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."forms"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."forms"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."form_versions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."form_versions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."form_versions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."form_versions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."form_submissions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("tenant_id" = any(array(select better_supabase.tenant_ids_with('forms.review'))) or
      "respondent_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."form_submissions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."form_submissions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."form_submissions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "form_versions_tenant_idx" on "better_supabase"."form_versions" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."forms"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."form_submissions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger "bsb_search_form_index"
  after insert or delete on "better_supabase"."forms"
  for each row
  execute function "better_supabase"."search_index_row"('form', 'id');

create trigger "bsb_search_form_index_u"
  after update of "id", "tenant_id", "title" on "better_supabase"."forms"
  for each row
  when
    (old."id" is distinct from new."id" or old."tenant_id" is distinct from new."tenant_id" or
    old."title" is distinct from new."title")
  execute function "better_supabase"."search_index_row"('form', 'id');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.forms deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"form","event_prefix":"form"}');

-- blocks.forms.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_form" (
  tenant      uuid,
  key         text,
  title       text,
  description text  default null,
  fields      jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_form"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."create_form"(uuid, text, text, text, jsonb) from public, anon;

grant execute
  on function "api"."create_form"(uuid, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."update_form" (
  form_id     uuid,
  title       text  default null,
  description text  default null,
  status      text  default null,
  fields      jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."update_form"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."update_form"(uuid, text, text, text, jsonb) from public, anon;

grant execute
  on function "api"."update_form"(uuid, text, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."publish_form_version" (
  form_id    uuid,
  definition jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."publish_form_version"($1, $2) $$;

revoke execute on function "api"."publish_form_version"(uuid, jsonb) from public, anon;

grant execute on function "api"."publish_form_version"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_form" (
  form_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_form"($1) $$;

revoke execute on function "api"."get_form"(uuid) from public, anon;

grant execute on function "api"."get_form"(uuid) to authenticated, service_role;

create or replace function "api"."get_form_version" (
  version_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_form_version"($1) $$;

revoke execute on function "api"."get_form_version"(uuid) from public, anon;

grant execute on function "api"."get_form_version"(uuid) to authenticated, service_role;

create or replace function "api"."list_forms" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_forms"($1, $2) $$;

revoke execute on function "api"."list_forms"(uuid, jsonb) from public, anon;

grant execute on function "api"."list_forms"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."page_form_submissions" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_form_submissions"($1, $2) $$;

revoke execute on function "api"."page_form_submissions"(uuid, jsonb) from public, anon;

grant execute on function "api"."page_form_submissions"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."submit_form" (
  form_id       uuid,
  answers       jsonb,
  subject_type  text    default null,
  subject_id    text    default null,
  submission_id uuid    default null,
  draft         boolean default false
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."submit_form"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."submit_form"(uuid, jsonb, text, text, uuid, boolean)
  from public, anon;

grant execute
  on function "api"."submit_form"(uuid, jsonb, text, text, uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."get_public_form" (
  token text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_public_form"($1) $$;

revoke execute on function "api"."get_public_form"(text) from public;

grant execute on function "api"."get_public_form"(text) to anon, authenticated, service_role;

create or replace function "api"."submit_public_form" (
  token         text,
  answers       jsonb,
  bot_token     text  default null,
  submission_id uuid  default null,
  attribution   jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."submit_public_form"($1, $2, $3, $4, $5) $$;

revoke execute on function "api"."submit_public_form"(text, jsonb, text, uuid, jsonb) from public;

grant execute
  on function "api"."submit_public_form"(text, jsonb, text, uuid, jsonb)
  to anon, authenticated, service_role;

create or replace function "api"."start_public_form" (
  token text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."start_public_form"($1) $$;

revoke execute on function "api"."start_public_form"(text) from public;

grant execute on function "api"."start_public_form"(text) to anon, authenticated, service_role;

create or replace function "api"."get_form_submission" (
  submission_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_form_submission"($1) $$;

revoke execute on function "api"."get_form_submission"(uuid) from public, anon;

grant execute on function "api"."get_form_submission"(uuid) to authenticated, service_role;

create or replace function "api"."list_form_submissions" (
  form_id          uuid,
  status           text        default null,
  page_size        integer     default 50,
  before           timestamptz default null,
  include_archived boolean     default false,
  before_id        uuid        default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_form_submissions"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."list_form_submissions"(uuid, text, integer, timestamptz, boolean, uuid)
  from public, anon;

grant execute
  on function "api"."list_form_submissions"(uuid, text, integer, timestamptz, boolean, uuid)
  to authenticated, service_role;

create or replace function "api"."form_nps" (
  form_id uuid,
  field   text        default null,
  since   timestamptz default null,
  until   timestamptz default null,
  bucket  text        default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."form_nps"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."form_nps"(uuid, text, timestamptz, timestamptz, text)
  from public, anon;

grant execute
  on function "api"."form_nps"(uuid, text, timestamptz, timestamptz, text)
  to authenticated, service_role;

create or replace function "api"."form_results" (
  form_id uuid,
  since   timestamptz default null,
  until   timestamptz default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."form_results"($1, $2, $3) $$;

revoke execute on function "api"."form_results"(uuid, timestamptz, timestamptz) from public, anon;

grant execute
  on function "api"."form_results"(uuid, timestamptz, timestamptz)
  to authenticated, service_role;

create or replace function "api"."review_form_submission" (
  submission_id uuid,
  status        text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."review_form_submission"($1, $2) $$;

revoke execute on function "api"."review_form_submission"(uuid, text) from public, anon;

grant execute on function "api"."review_form_submission"(uuid, text) to authenticated, service_role;

create or replace function "api"."archive_form_submission" (
  submission_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."archive_form_submission"($1) $$;

revoke execute on function "api"."archive_form_submission"(uuid) from public, anon;

grant execute on function "api"."archive_form_submission"(uuid) to authenticated, service_role;

create or replace function "api"."restore_form_submission" (
  submission_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."restore_form_submission"($1) $$;

revoke execute on function "api"."restore_form_submission"(uuid) from public, anon;

grant execute on function "api"."restore_form_submission"(uuid) to authenticated, service_role;

create or replace function "api"."purge_form_submission" (
  submission_id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."purge_form_submission"($1) $$;

revoke execute on function "api"."purge_form_submission"(uuid) from public, anon;

grant execute on function "api"."purge_form_submission"(uuid) to authenticated, service_role;
