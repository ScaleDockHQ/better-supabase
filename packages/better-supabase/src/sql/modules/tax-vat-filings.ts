import type { BlockSqlContext } from "../context.ts";

import { fail, userGrant } from "../shared.ts";
import { taxSql, VAT_FILING_KINDS, VAT_FILING_STATUSES } from "./tax-sql.ts";

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/**
 * `record_vat_filing` and `list_vat_filings`: the VAT returns and ICP listings
 * as filed, kept so a later change to the postings of a filed period can be
 * reported per box.
 */
export function taxVatFilings(ctx: BlockSqlContext): string {
  const q = taxSql(ctx);
  const { fn } = q;
  const idType = ctx.idType;
  const filings = q.vatFilings;
  const f = (column: string): string => ctx.col("vatFilings", column);

  const filingJson = (row: string, supplement = "null"): string =>
    `jsonb_build_object('id', ${row}.${f("id")}, 'organizationId', ${row}.${f("tenant")}, 'legalEntityId', ${row}.${f("legalEntity")}, 'kind', ${row}.${f("kind")}, 'periodStart', ${row}.${f("periodStart")}, 'periodEnd', ${row}.${f("periodEnd")}, 'sequence', ${row}.${f("sequence")}, 'label', ${row}.${f("label")}, 'currency', ${row}.${f("currency")}, 'status', ${row}.${f("status")}, 'reference', ${row}.${f("reference")}, 'payload', ${row}.${f("payload")}, 'filedBy', ${row}.${f("filedBy")}, 'filedAt', ${row}.${f("filedAt")}, 'supplement', ${supplement})`;

  const invalid = (message: string): string =>
    fail("TAX_VAT_FILING_INVALID", message, "22023");

  return `
-- Records a VAT return or an ICP listing as filed. The first filing of a period
-- and kind gets sequence 1, and filing the period again adds the next one: a
-- supplementary return. A filing is never changed or deleted. status is what
-- the tax authority answered: pending, accepted or rejected.
create or replace function ${fn("record_vat_filing")}(tenant ${idType}, kind text, since date, until date, legal_entity_id uuid default null, label text default null, currency text default null, payload jsonb default null, reference text default null, status text default 'pending')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${filings}%rowtype;
  v_sequence integer;
  v_supplement boolean;
  v_label text := nullif(trim(record_vat_filing.label), '');
begin
  if not ${q.allowed("record_vat_filing.tenant", q.manage)} then
    ${q.forbidden("not allowed to record VAT filings")}
  end if;
  if record_vat_filing.kind is null or record_vat_filing.kind not in (${list(VAT_FILING_KINDS)}) then
    ${invalid("kind is vat-return or icp")}
  end if;
  if record_vat_filing.status is null or record_vat_filing.status not in (${list(VAT_FILING_STATUSES)}) then
    ${invalid("status is pending, accepted or rejected")}
  end if;
  if record_vat_filing.since is null or record_vat_filing.until is null or record_vat_filing.until < record_vat_filing.since then
    ${invalid("a filing needs a period with a start on or before its end")}
  end if;
  if record_vat_filing.currency is null or upper(record_vat_filing.currency) !~ '^[A-Z]{3}$' then
    ${invalid("currency must be a three letter code")}
  end if;
  if record_vat_filing.payload is null or jsonb_typeof(record_vat_filing.payload) <> 'object' then
    ${invalid("payload holds the filed figures as an object")}
  end if;
  if v_label is not null and length(v_label) > 50 then
    ${invalid("label is at most 50 characters")}
  end if;
  select coalesce(max(y.${f("sequence")}), 0) + 1,
    coalesce(bool_or(y.${f("status")} <> 'rejected'), false)
  into v_sequence, v_supplement
  from ${filings} y
  where y.${f("tenant")} = record_vat_filing.tenant
    and y.${f("legalEntity")} is not distinct from record_vat_filing.legal_entity_id
    and y.${f("kind")} = record_vat_filing.kind
    and y.${f("periodStart")} = record_vat_filing.since and y.${f("periodEnd")} = record_vat_filing.until;
  insert into ${filings} (${f("tenant")}, ${f("legalEntity")}, ${f("kind")}, ${f("periodStart")}, ${f("periodEnd")}, ${f("sequence")}, ${f("label")}, ${f("currency")}, ${f("status")}, ${f("reference")}, ${f("payload")}, ${f("filedBy")})
  values (record_vat_filing.tenant, record_vat_filing.legal_entity_id, record_vat_filing.kind, record_vat_filing.since, record_vat_filing.until, v_sequence,
    coalesce(v_label, to_char(record_vat_filing.since, 'YYYY-MM-DD') || '/' || to_char(record_vat_filing.until, 'YYYY-MM-DD')),
    upper(record_vat_filing.currency), record_vat_filing.status, nullif(trim(record_vat_filing.reference), ''), record_vat_filing.payload, (select auth.uid()))
  returning * into v_row;
  return ${filingJson("v_row", "v_supplement")};
end;
$$;
${userGrant(`${fn("record_vat_filing")}(${idType}, text, date, date, uuid, text, text, jsonb, text, text)`)}

-- The filings of an organization, the latest period first and within a period
-- the highest sequence first. kind and legal_entity_id narrow the list; a null
-- legal_entity_id lists every entity.
create or replace function ${fn("list_vat_filings")}(tenant ${idType}, kind text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${q.allowed("list_vat_filings.tenant", q.read)} then
    ${q.forbidden("not allowed to read VAT filings")}
  end if;
  return (
    select coalesce(jsonb_agg(${filingJson("x")} order by x.${f("periodStart")} desc, x.${f("periodEnd")} desc, x.${f("kind")}, x.${f("sequence")} desc), '[]'::jsonb)
    from ${filings} x
    where x.${f("tenant")} = list_vat_filings.tenant
      and (list_vat_filings.kind is null or x.${f("kind")} = list_vat_filings.kind)
      and (list_vat_filings.legal_entity_id is null or x.${f("legalEntity")} = list_vat_filings.legal_entity_id)
  );
end;
$$;
${userGrant(`${fn("list_vat_filings")}(${idType}, text, uuid)`)}
`;
}
