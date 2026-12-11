-- @bsb-migration reviewed_upgrade 0.108.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- organizations: version 1 to 2. organization_profiles.default_rate numeric becomes default_rate_minor bigint in the minor units of the profile's currency, which is checked as an upper case ISO 4217 code. The step upper-cases stored currencies, clears the ones that are still not a code, and converts each stored rate with its currency's minor units; a rate without a known currency is cleared. The import takes defaultRate as money JSON, { amount, currency }.
update "better_supabase"."organization_profiles" set "currency" = upper(btrim("currency")) where "currency" <> upper(btrim("currency"));
update "better_supabase"."organization_profiles" set "currency" = null where "currency" !~ '^[A-Z]{3}$';
do $$ begin if exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'organization_profiles' and column_name = 'default_rate') then alter table "better_supabase"."organization_profiles" add column if not exists "default_rate_minor" bigint;
update "better_supabase"."organization_profiles" set "default_rate_minor" = round(default_rate * power(10::numeric, (select c.units from (values ('AED', 2), ('AFN', 2), ('ALL', 2), ('AMD', 2), ('AOA', 2), ('ARS', 2), ('AUD', 2), ('AWG', 2), ('AZN', 2), ('BAM', 2), ('BBD', 2), ('BDT', 2), ('BHD', 3), ('BIF', 0), ('BMD', 2), ('BND', 2), ('BOB', 2), ('BOV', 2), ('BRL', 2), ('BSD', 2), ('BTN', 2), ('BWP', 2), ('BYN', 2), ('BZD', 2), ('CAD', 2), ('CDF', 2), ('CHE', 2), ('CHF', 2), ('CHW', 2), ('CLF', 4), ('CLP', 0), ('CNY', 2), ('COP', 2), ('COU', 2), ('CRC', 2), ('CUP', 2), ('CVE', 2), ('CZK', 2), ('DJF', 0), ('DKK', 2), ('DOP', 2), ('DZD', 2), ('EGP', 2), ('ERN', 2), ('ETB', 2), ('EUR', 2), ('FJD', 2), ('FKP', 2), ('GBP', 2), ('GEL', 2), ('GHS', 2), ('GIP', 2), ('GMD', 2), ('GNF', 0), ('GTQ', 2), ('GYD', 2), ('HKD', 2), ('HNL', 2), ('HTG', 2), ('HUF', 2), ('IDR', 2), ('ILS', 2), ('INR', 2), ('IQD', 3), ('IRR', 2), ('ISK', 0), ('JMD', 2), ('JOD', 3), ('JPY', 0), ('KES', 2), ('KGS', 2), ('KHR', 2), ('KMF', 0), ('KPW', 2), ('KRW', 0), ('KWD', 3), ('KYD', 2), ('KZT', 2), ('LAK', 2), ('LBP', 2), ('LKR', 2), ('LRD', 2), ('LSL', 2), ('LYD', 3), ('MAD', 2), ('MDL', 2), ('MGA', 2), ('MKD', 2), ('MMK', 2), ('MNT', 2), ('MOP', 2), ('MRU', 2), ('MUR', 2), ('MVR', 2), ('MWK', 2), ('MXN', 2), ('MXV', 2), ('MYR', 2), ('MZN', 2), ('NAD', 2), ('NGN', 2), ('NIO', 2), ('NOK', 2), ('NPR', 2), ('NZD', 2), ('OMR', 3), ('PAB', 2), ('PEN', 2), ('PGK', 2), ('PHP', 2), ('PKR', 2), ('PLN', 2), ('PYG', 0), ('QAR', 2), ('RON', 2), ('RSD', 2), ('RUB', 2), ('RWF', 0), ('SAR', 2), ('SBD', 2), ('SCR', 2), ('SDG', 2), ('SEK', 2), ('SGD', 2), ('SHP', 2), ('SLE', 2), ('SOS', 2), ('SRD', 2), ('SSP', 2), ('STN', 2), ('SVC', 2), ('SYP', 2), ('SZL', 2), ('THB', 2), ('TJS', 2), ('TMT', 2), ('TND', 3), ('TOP', 2), ('TRY', 2), ('TTD', 2), ('TWD', 2), ('TZS', 2), ('UAH', 2), ('UGX', 0), ('USD', 2), ('USN', 2), ('UYI', 0), ('UYU', 2), ('UYW', 4), ('UZS', 2), ('VED', 2), ('VES', 2), ('VND', 0), ('VUV', 0), ('WST', 2), ('XAD', 2), ('XAF', 0), ('XCD', 2), ('XCG', 2), ('XOF', 0), ('XPF', 0), ('YER', 2), ('ZAR', 2), ('ZMW', 2), ('ZWG', 2)) as c (code, units) where c.code = "currency")))::bigint where default_rate is not null;
alter table "better_supabase"."organization_profiles" drop column default_rate; end if; end $$;

-- drive: version 2 to 3. Stores every node name in NFC without control or format characters, as the new drive_node_name trigger requires; live siblings whose names then collide get a suffix with the start of their id.
-- Changes your own table large_app.file_node.
with named as (
  select x."id" as id, x."name" as stored, coalesce(nullif(btrim(regexp_replace(normalize(x."name", NFC), '((?<=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF\uFE0F])\u200D(?=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF]))|(\U0001F3F4[\U000E0020-\U000E007E]+\U000E007F)|[\u0001-\u001F\u007F-\u009F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890-\u0891\u08E2\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F]', '\1\2', 'g')), ''), 'file') as name, (true and true) as live,
    x."organization_id"::text as tenant, null::uuid as drive,
    coalesce(x."parent_id", '00000000-0000-0000-0000-000000000000'::uuid) as parent,
    x."created_at" as created_at
  from "large_app"."file_node" x
), ranked as (
  select named.*, row_number() over (
    partition by live, tenant, drive, parent, lower(name)
    order by (lower(stored) = lower(name)) desc, created_at, id
  ) as position
  from named
)
update "large_app"."file_node" x set "name" = case
  when r.live and r.position > 1
    then regexp_replace(left(r.name, 240), '(\.[^.]{1,16})?$', ' (' || left(r.id::text, 8) || ')\1')
  else r.name
end
from ranked r
where x."id" = r.id
  and ((r.stored is not nfc normalized or regexp_replace(regexp_replace(r.stored, '(?<=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF\uFE0F])\u200D(?=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF])', '', 'g'), '\U0001F3F4[\U000E0020-\U000E007E]+\U000E007F', '', 'g') ~ '[\u0001-\u001F\u007F-\u009F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890-\u0891\u08E2\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F]') or (r.live and r.position > 1));

-- attachments: version 10 to 11. Names are stored in NFC without control or format characters, which a trigger enforces from now on; the step rewrites stored names. The media type check follows RFC 6838, and detected_mime_type holds the type the scan job read from the file's bytes. set_attachment_status takes detected_mime_type.
update "better_supabase"."attachments" x set "name" = coalesce(nullif(btrim(regexp_replace(normalize(x."name", NFC), '((?<=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF\uFE0F])\u200D(?=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF]))|(\U0001F3F4[\U000E0020-\U000E007E]+\U000E007F)|[\u0001-\u001F\u007F-\u009F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890-\u0891\u08E2\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F]', '\1\2', 'g')), ''), 'file')
where (x."name" is not nfc normalized or regexp_replace(regexp_replace(x."name", '(?<=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF\uFE0F])\u200D(?=[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2190-\u2BFF\u3030\u303D\u3297\u3299\U0001F000-\U0001FAFF])', '', 'g'), '\U0001F3F4[\U000E0020-\U000E007E]+\U000E007F', '', 'g') ~ '[\u0001-\u001F\u007F-\u009F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890-\u0891\u08E2\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F]');
