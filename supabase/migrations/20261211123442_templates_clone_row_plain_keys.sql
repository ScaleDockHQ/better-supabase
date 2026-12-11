SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.clone_row (
  target    regclass,
  source    uuid,
  overrides jsonb    DEFAULT NULL::jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row jsonb;
  v_new uuid := gen_random_uuid();
  v_template uuid;
  v_cols text;
  v_vals text;
  v_child record;
begin
  execute format('select to_jsonb(t) from %s t where t.id = $1', target) into v_row using source;
  if v_row is null then
    raise exception 'No such row' using errcode = 'P0002', hint = 'TEMPLATE_NOT_FOUND';
  end if;
  v_template := nullif(v_row ->> 'template_id', '')::uuid;
  v_row := v_row || coalesce(overrides, '{}'::jsonb) || jsonb_build_object('id', v_new);
  if not (coalesce(overrides, '{}'::jsonb) ? 'template_id') then
    v_row := v_row || jsonb_build_object('template_id', null);
  end if;
  if v_template is not null and not (coalesce(overrides, '{}'::jsonb) ? 'source_template_id') then
    v_row := v_row || jsonb_build_object('source_template_id', v_template);
  end if;
  select string_agg(format('%I', key), ', '), string_agg(format('%L', value), ', ')
    into v_cols, v_vals
    from jsonb_each_text(v_row);
  execute format('insert into %s (%s) values (%s)', target, v_cols, v_vals);
  for v_child in
    select c.conrelid::regclass as child, a.attname as parent
    from pg_catalog.pg_constraint c
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
    where c.confrelid = target and c.contype = 'f' and c.conrelid <> target
      and cardinality(c.conkey) = 1 and a.attgenerated = ''
  loop
    execute format(
      'insert into %s select (jsonb_populate_record(null::%s, to_jsonb(x) || jsonb_build_object(%L, $1, ''id'', gen_random_uuid()))).* from %s x where x.%I = $2',
      v_child.child, v_child.child, v_child.parent, v_child.child, v_child.parent
    ) using v_new, source;
  end loop;
  return v_new;
end;
$function$;
