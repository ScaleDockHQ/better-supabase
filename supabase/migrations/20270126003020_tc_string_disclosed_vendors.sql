SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.parse_tc_string (
  tc_string text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$function$;
