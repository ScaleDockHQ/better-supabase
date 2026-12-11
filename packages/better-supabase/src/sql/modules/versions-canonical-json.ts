import type { BlockSqlContext } from "../context.ts";

/**
 * `canonical_json(jsonb)`: the RFC 8785 (JCS) form of a JSON value, the SQL
 * twin of `jcs` in TypeScript. Object keys sort by their UTF-16 code units
 * (`canonical_json_key`), numbers print as ECMAScript does
 * (`canonical_json_number`), and strings use the escapes jsonb's own output
 * uses, which are the ones RFC 8785 asks for.
 */
export function canonicalJsonSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);

  return `-- The UTF-16 code units of a key as big-endian bytes: RFC 8785 sorts object
-- keys by them, which differs from the UTF-8 byte order above U+FFFF.
create or replace function ${fn("canonical_json_key")}(key text)
returns bytea
language sql
immutable
strict
parallel safe
set search_path = ''
as $$
  select coalesce(string_agg(
    case when ascii(t.c) < 65536
      then decode(lpad(to_hex(ascii(t.c)), 4, '0'), 'hex')
      else decode(to_hex(55296 + ((ascii(t.c) - 65536) >> 10)) || to_hex(56320 + ((ascii(t.c) - 65536) & 1023)), 'hex')
    end, ''::bytea order by t.i), ''::bytea)
  from regexp_split_to_table(canonical_json_key.key, '') with ordinality as t(c, i)
$$;

-- A JSON number as ECMAScript prints the nearest double (RFC 8785 section
-- 3.2.2.3): the shortest digits that round-trip, plain notation from 1e-6 up
-- to 1e21, exponent notation outside it.
create or replace function ${fn("canonical_json_number")}(value numeric)
returns text
language plpgsql
immutable
strict
parallel safe
set search_path = ''
set extra_float_digits = 1
as $$
declare
  v_text text := canonical_json_number.value::float8::text;
  v_sign text := '';
  v_mantissa text;
  v_exp integer := 0;
  v_point integer;
  v_digits text;
  v_n integer;
  v_k integer;
begin
  if left(v_text, 1) = '-' then
    v_sign := '-';
    v_text := substr(v_text, 2);
  end if;
  v_mantissa := split_part(v_text, 'e', 1);
  if position('e' in v_text) > 0 then
    v_exp := split_part(v_text, 'e', 2)::integer;
  end if;
  v_point := position('.' in v_mantissa);
  if v_point = 0 then
    v_point := length(v_mantissa) + 1;
  end if;
  v_digits := replace(v_mantissa, '.', '');
  v_n := v_point - 1 + v_exp;
  v_k := length(v_digits);
  v_digits := ltrim(v_digits, '0');
  v_n := v_n - (v_k - length(v_digits));
  v_digits := rtrim(v_digits, '0');
  v_k := length(v_digits);
  if v_k = 0 then
    return '0';
  end if;
  if v_k <= v_n and v_n <= 21 then
    return v_sign || v_digits || repeat('0', v_n - v_k);
  end if;
  if v_n > 0 and v_n <= 21 then
    return v_sign || left(v_digits, v_n) || '.' || substr(v_digits, v_n + 1);
  end if;
  if v_n > -6 and v_n <= 0 then
    return v_sign || '0.' || repeat('0', -v_n) || v_digits;
  end if;
  return v_sign || left(v_digits, 1) || case when v_k > 1 then '.' || substr(v_digits, 2) else '' end
    || 'e' || case when v_n - 1 >= 0 then '+' else '-' end || abs(v_n - 1)::text;
end;
$$;

-- The RFC 8785 canonical JSON of a value; a version's hash_version 3 hashes it.
create or replace function ${fn("canonical_json")}(value jsonb)
returns text
language plpgsql
immutable
strict
parallel safe
set search_path = ''
as $$
begin
  case jsonb_typeof(canonical_json.value)
    when 'object' then
      return '{' || coalesce((
        select string_agg(to_jsonb(e.key)::text || ':' || ${fn("canonical_json")}(e.value), ',' order by ${fn("canonical_json_key")}(e.key))
        from jsonb_each(canonical_json.value) e
      ), '') || '}';
    when 'array' then
      return '[' || coalesce((
        select string_agg(${fn("canonical_json")}(e.value), ',' order by e.i)
        from jsonb_array_elements(canonical_json.value) with ordinality as e(value, i)
      ), '') || ']';
    when 'number' then
      return ${fn("canonical_json_number")}(canonical_json.value::numeric);
    else
      return canonical_json.value::text;
  end case;
end;
$$;
revoke execute on function ${fn("canonical_json_key")}(text) from public, anon;
revoke execute on function ${fn("canonical_json_number")}(numeric) from public, anon;
revoke execute on function ${fn("canonical_json")}(jsonb) from public, anon;
grant execute on function ${fn("canonical_json_key")}(text) to authenticated, service_role;
grant execute on function ${fn("canonical_json_number")}(numeric) to authenticated, service_role;
grant execute on function ${fn("canonical_json")}(jsonb) to authenticated, service_role;`;
}
