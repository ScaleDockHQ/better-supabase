import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  pageSize,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the agreement reads return next to the extra columns. */
export const FINANCING_RESERVED = ["fields"] as const;

/** The memo key of each ledger transaction kind an agreement posts. */
const MEMO = {
  "financing.funded": "memo_key => 'financing.funded'",
  "financing.installment": "memo_key => 'financing.installment'",
  "financing.settlement": "memo_key => 'financing.settlement'",
  "financing.residual": "memo_key => 'financing.residual'",
  "financing.excess_usage": "memo_key => 'financing.excess_usage'",
  "financing.called_in": "memo_key => 'financing.called_in'",
} as const;

/** The financing module's functions. */
export function financingFunctions(ctx: BlockSqlContext): string {
  const assets = ctx.of("assets");
  const ledger = ctx.of("ledger");
  const agreements = ctx.table("agreements");
  const installments = ctx.table("installments");
  const g = (column: string): string => ctx.col("agreements", column);
  const i = (column: string): string => ctx.col("installments", column);
  const as = (column: string): string => assets.col("assets", column);
  const la = (column: string): string => ledger.col("accounts", column);
  const lb = (column: string): string => ledger.col("balances", column);
  const lt = (column: string): string => ledger.col("transactions", column);
  const fn = (name: string): string => ctx.fn(name);

  const idType = ctx.idType;
  const extras = ctx.extraColumns("agreements", FINANCING_RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("financing");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const e = (name: string): string => ctx.resolved.entityNaming.rename(name);

  const agreementType =
    ctx.resolved.entities["financing_agreement"]?.to.singular ??
    "financing_agreement";

  const agreementKey = sqlString(e("financingAgreementId"));

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("FINANCING_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "FINANCING_AGREEMENT_NOT_FOUND",
    "no such financing agreement you can read",
    "P0002",
  );

  const statusInvalid = (message: string): string =>
    conflict("FINANCING_AGREEMENT_STATUS_INVALID", message);

  // Ledger accounts, debit positive: the principal still to be repaid, what
  // is due and unpaid, and shared accounts per currency for the amount paid
  // out, interest and fee income, cash received and assets taken back.
  const principalCode = (id: string): string =>
    `'financing.principal:' || ${id}::text`;

  const receivableCode = (id: string): string =>
    `'financing.receivable:' || ${id}::text`;

  const ownAccount = (
    row: string,
    kind: string,
    code: string,
    name: string,
  ): string =>
    `${ledger.fn("ledger_account_for")}(${row}.${g("tenant")}, '${kind}', ${code}, '${name} ' || ${row}.${g("title")},
      ${row}.${g("currency")}::text, 0::smallint, ${sqlString(agreementType)}, ${row}.${g("id")}::text, null, true, ${read}, 'financing',
      jsonb_build_object(${agreementKey}, ${row}.${g("id")}))`;

  const principalAccount = (row: string): string =>
    ownAccount(
      row,
      "financing_principal",
      principalCode(`${row}.${g("id")}`),
      "Principal",
    );

  const receivableAccount = (row: string): string =>
    ownAccount(
      row,
      "financing_receivable",
      receivableCode(`${row}.${g("id")}`),
      "Due",
    );

  const sharedAccount = (row: string, kind: string, name: string): string =>
    `${ledger.fn("ledger_account_for")}(${row}.${g("tenant")}, 'financing_${kind}', 'financing.${kind}:' || ${row}.${g("currency")}, '${name} ' || ${row}.${g("currency")},
      ${row}.${g("currency")}::text, 0::smallint, null, null, null, true, ${read}, 'financing', null)`;

  const balanceOf = (row: string, code: string): string =>
    `coalesce((select y.${lb("balance")} from ${ledger.table("accounts")} x join ${ledger.table("balances")} y on y.${lb("account")} = x.${la("id")}
      where x.${la("tenant")} = ${row}.${g("tenant")} and x.${la("code")} = ${code}), 0)`;

  const outstanding = (row: string): string =>
    balanceOf(row, principalCode(`${row}.${g("id")}`));

  const balanceDue = (row: string): string =>
    balanceOf(row, receivableCode(`${row}.${g("id")}`));

  /**
   * A ledger post: lines is a list of [account, amount] pairs summing to zero.
   * Zero lines, such as no fees or a month without interest, are left out.
   */
  const post = (
    row: string,
    kind: keyof typeof MEMO,
    lines: readonly (readonly [string, string])[],
    memo: string,
    key: string,
    effective = "null",
    params = "'{}'::jsonb",
  ): string => `${ledger.fn("ledger_post")}(${row}.${g("tenant")}, '${kind}',
        (select jsonb_agg(z) from jsonb_array_elements(jsonb_build_array(${lines.map(([account, amount]) => `jsonb_build_object('account', ${account}, 'amount', ${amount})`).join(",\n          ")})) z
          where (z ->> 'amount')::bigint <> 0),
        'financing', ${row}.${g("id")}::text, ${memo}, ${key}, ${effective},
        jsonb_build_object(${agreementKey}, ${row}.${g("id")}),
        ${MEMO[kind]}, memo_params => ${params})`;

  const nextDue = (row: string): string =>
    `(select jsonb_build_object('dueOn', y.${i("dueOn")}, 'amount', y.${i("amount")}::text) from ${installments} y
      where y.${i("agreement")} = ${row}.${g("id")} and y.${i("status")} = 'scheduled' order by y.${i("sequence")} limit 1)`;

  const agreementJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${g("id")}, 'organizationId', ${row}.${g("tenant")}, 'assetId', ${row}.${g("asset")},
      'partyType', ${row}.${g("partyType")}, 'partyId', ${row}.${g("partyId")}, 'title', ${row}.${g("title")}, 'kind', ${row}.${g("kind")},
      'status', ${row}.${g("status")}, 'currency', ${row}.${g("currency")}, 'price', ${row}.${g("price")}::text,
      'downPayment', ${row}.${g("downPayment")}::text, 'fees', ${row}.${g("fees")}::text, 'principal', ${row}.${g("principal")}::text,
      'annualRateBps', ${row}.${g("annualRateBps")}, 'termMonths', ${row}.${g("termMonths")}, 'balloon', ${row}.${g("balloon")}::text,
      'payment', ${row}.${g("payment")}::text, 'startsOn', ${row}.${g("startsOn")}, 'firstDueOn', ${row}.${g("firstDueOn")},
      'usageAllowance', ${row}.${g("usageAllowance")}::text, 'usageUnit', ${row}.${g("usageUnit")}, 'excessPrice', ${row}.${g("excessPrice")}::text,
      'startMeter', ${row}.${g("startMeter")}::text, 'endMeter', ${row}.${g("endMeter")}::text,
      'outstandingPrincipal', ${outstanding(row)}::text, 'balanceDue', ${balanceDue(row)}::text, 'nextDue', ${nextDue(row)},
      'activatedAt', ${row}.${g("activatedAt")}, 'endedOn', ${row}.${g("endedOn")}, 'endReason', ${row}.${g("endReason")},
      'metadata', ${row}.${g("metadata")}, 'createdBy', ${row}.${g("createdBy")}, 'createdAt', ${row}.${g("createdAt")},
      'updatedAt', ${row}.${g("updatedAt")}${extraFieldsJson(row, extras)})`;

  const installmentJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${i("id")}, 'agreementId', ${row}.${i("agreement")}, 'sequence', ${row}.${i("sequence")},
      'kind', ${row}.${i("kind")}, 'dueOn', ${row}.${i("dueOn")}, 'amount', ${row}.${i("amount")}::text,
      'principal', ${row}.${i("principal")}::text, 'interest', ${row}.${i("interest")}::text,
      'balanceAfter', ${row}.${i("balanceAfter")}::text, 'status', ${row}.${i("status")},
      'transactionId', ${row}.${i("transaction")}, 'postedAt', ${row}.${i("postedAt")}, 'currency', v_row.${g("currency")})`;

  const agreementRecord = (
    type: string,
    row: string,
    summary: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${g("tenant")}, 'id', ${row}.${g("id")}, 'kind', ${row}.${g("kind")}, 'assetId', ${row}.${g("asset")}, 'partyType', ${row}.${g("partyType")}, 'partyId', ${row}.${g("partyId")}, 'status', ${row}.${g("status")}, 'principal', ${row}.${g("principal")}::text, 'payment', ${row}.${g("payment")}::text, 'currency', ${row}.${g("currency")})`,
      subject: `'financing-agreements/' || ${row}.${g("id")}::text`,
      tenant: `${row}.${g("tenant")}`,
      audit: {
        category: "billing",
        targetType: "financing_agreement",
        recordId: `${row}.${g("id")}::text`,
        targetLabel: `${row}.${g("title")}`,
        summary: `'${summary}'`,
      },
    });

  /** Posts installment v_inst of agreement v_row: due now, out of principal. */
  const postInstallment = `
      v_tx := ${post(
        "v_row",
        "financing.installment",
        [
          [receivableAccount("v_row"), `v_inst.${i("amount")}`],
          [principalAccount("v_row"), `-v_inst.${i("principal")}`],
          [
            sharedAccount("v_row", "income", "Financing income"),
            `-v_inst.${i("interest")}`,
          ],
        ],
        `'Installment ' || v_inst.${i("sequence")}`,
        `'financing.installment:' || v_row.${g("id")}::text || ':' || v_inst.${i("sequence")}`,
        `v_inst.${i("dueOn")}::timestamptz`,
        `jsonb_build_object('sequence', v_inst.${i("sequence")})`,
      )};
      update ${installments} y set ${i("status")} = 'posted', ${i("transaction")} = v_tx, ${i("postedAt")} = now()
        where y.${i("id")} = v_inst.${i("id")};
      ${ctx.record({
        type: "financing_agreement.charged",
        payload: `jsonb_build_object('organizationId', v_row.${g("tenant")}, 'id', v_row.${g("id")}, 'installmentId', v_inst.${i("id")}, 'sequence', v_inst.${i("sequence")}, 'dueOn', v_inst.${i("dueOn")}, 'amount', v_inst.${i("amount")}::text, 'currency', v_row.${g("currency")}, 'transactionId', v_tx)`,
        subject: `'financing-agreements/' || v_row.${g("id")}::text`,
        tenant: `v_row.${g("tenant")}`,
        audit: {
          category: "billing",
          targetType: "financing_agreement",
          recordId: `v_row.${g("id")}::text`,
          targetLabel: `v_row.${g("title")}`,
          summary: `'posted installment ' || v_inst.${i("sequence")}`,
          summaryParams: `jsonb_build_object('sequence', v_inst.${i("sequence")})`,
        },
      })}`;

  /**
   * Reads terms (a jsonb variable) into the v_ variables both quote_financing
   * and create_financing_agreement declare, and checks them.
   */
  const readTerms = (terms: string): string => `
  begin
    v_kind := coalesce(nullif(${terms} ->> 'kind', ''), 'loan');
    v_price := (${terms} ->> 'price')::bigint;
    v_down := coalesce((${terms} ->> 'downPayment')::bigint, 0);
    v_fees := coalesce((${terms} ->> 'fees')::bigint, 0);
    v_rate := coalesce((${terms} ->> 'annualRateBps')::integer, 0);
    v_term := (${terms} ->> 'termMonths')::integer;
    v_balloon := coalesce((${terms} ->> 'balloon')::bigint, 0);
    v_starts := coalesce((${terms} ->> 'startsOn')::date, current_date);
    v_first := coalesce((${terms} ->> 'firstDueOn')::date, (v_starts + interval '1 month')::date);
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      ${invalid("FINANCING_TERMS_INVALID", "terms hold whole minor units, a rate in basis points, a term in months and ISO dates")}
  end;
  if v_kind not in ('loan', 'hire_purchase', 'finance_lease', 'operating_lease') then
    ${invalid("FINANCING_TERMS_INVALID", "kind is loan, hire_purchase, finance_lease or operating_lease")}
  end if;
  if v_price is null or v_price <= 0 or v_down < 0 or v_down >= v_price or v_fees < 0 then
    ${invalid("FINANCING_TERMS_INVALID", "the price is more than zero and more than the down payment, and fees are zero or more")}
  end if;
  if v_term is null or v_term not between 1 and 600 or v_rate not between 0 and 100000 then
    ${invalid("FINANCING_TERMS_INVALID", "the term is 1 to 600 months and the rate 0 to 100000 basis points")}
  end if;
  v_principal := v_price - v_down + v_fees;
  if v_balloon < 0 or v_balloon >= v_principal then
    ${invalid("FINANCING_TERMS_INVALID", "a balloon or residual is zero or more and less than the amount financed")}
  end if;
  if v_first < v_starts then
    ${invalid("FINANCING_TERMS_INVALID", "the first installment is due on or after the start")}
  end if;
  v_schedule := ${fn("financing_schedule")}(v_principal, v_rate, v_term, v_balloon, v_first, v_kind in ('loan', 'hire_purchase'));`;

  const termsDeclare = `
  v_kind text;
  v_price bigint;
  v_down bigint;
  v_fees bigint;
  v_rate integer;
  v_term integer;
  v_balloon bigint;
  v_starts date;
  v_first date;
  v_principal bigint;
  v_schedule jsonb;`;

  const getAgreement = (
    id: string,
    permission: string,
    lock = false,
  ): string => `
  select * into v_row from ${agreements} x where x.${g("id")} = ${id}${lock ? " for update" : ""};
  if not found or not ${can(`v_row.${g("tenant")}`, permission)} then
    ${notFound}
  end if;`;

  const agreementKeys = (
    first: "startsOn" | "createdAt",
  ): readonly {
    readonly expr: string;
    readonly dir: "asc" | "desc";
    readonly type: string;
  }[] => [
    {
      expr: `x.${g(first)}`,
      dir: "desc",
      type: first === "createdAt" ? "timestamptz" : "date",
    },
    { expr: `x.${g("id")}`, dir: "asc", type: "uuid" },
  ];

  const agreementList = {
    name: "list_financing_agreements",
    from: agreements,
    alias: "x",
    where: [
      `x.${g("tenant")} = list_financing_agreements.tenant`,
      filterAny("status", `x.${g("status")}`),
      filterAny("kind", `x.${g("kind")}`),
      filterAny("assetId", `x.${g("asset")}`, "uuid"),
      filterAny("partyType", `x.${g("partyType")}`),
      filterAny("partyId", `x.${g("partyId")}`),
      `(v_search is null or x.${g("title")} ilike v_search)`,
    ],
    keys: agreementKeys("startsOn"),
    sorts: {
      startsOn: agreementKeys("startsOn"),
      createdAt: agreementKeys("createdAt"),
    },
    facets: { status: `x.${g("status")}`, kind: `x.${g("kind")}` },
    rowJson: agreementJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) =>
      fail("FINANCING_AGREEMENT_INVALID", message, "22023"),
  } as const;

  return `
-- The monthly annuity schedule of an amount financed: each installment's
-- interest on the balance at annual_rate_bps / 12, the rest off the
-- principal, so the balance reaches balloon after term_months. The last
-- installment takes the rounding. With schedule_balloon the balloon is a
-- last installment of its own on the same day; a lease keeps it as the
-- residual value instead. Pure arithmetic over its arguments.
create or replace function ${fn("financing_schedule")}(principal bigint, annual_rate_bps integer, term_months integer, balloon bigint, first_due_on date, schedule_balloon boolean)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_r numeric := financing_schedule.annual_rate_bps / 120000.0;
  v_n integer := financing_schedule.term_months;
  v_balance bigint := financing_schedule.principal;
  v_pay bigint;
  v_interest bigint;
  v_part bigint;
  v_due date;
  v_out jsonb := '[]'::jsonb;
begin
  if v_r = 0 then
    v_pay := round((financing_schedule.principal - financing_schedule.balloon)::numeric / v_n);
  else
    v_pay := round((financing_schedule.principal - financing_schedule.balloon / power(1 + v_r, v_n)) * v_r / (1 - power(1 + v_r, -v_n)));
  end if;
  for v_k in 1..v_n loop
    v_interest := round(v_balance * v_r);
    v_part := case when v_k = v_n then v_balance - financing_schedule.balloon else least(v_pay - v_interest, v_balance - financing_schedule.balloon) end;
    v_balance := v_balance - v_part;
    v_due := (financing_schedule.first_due_on + make_interval(months => v_k - 1))::date;
    v_out := v_out || jsonb_build_object('sequence', v_k, 'kind', 'regular', 'dueOn', v_due, 'amount', (v_part + v_interest)::text,
      'principal', v_part::text, 'interest', v_interest::text, 'balanceAfter', v_balance::text);
  end loop;
  if financing_schedule.schedule_balloon and financing_schedule.balloon > 0 then
    v_out := v_out || jsonb_build_object('sequence', v_n + 1, 'kind', 'balloon', 'dueOn', v_due, 'amount', financing_schedule.balloon::text,
      'principal', financing_schedule.balloon::text, 'interest', '0', 'balanceAfter', '0');
  end if;
  return v_out;
end;
$$;
revoke execute on function ${fn("financing_schedule")}(bigint, integer, integer, bigint, date, boolean) from public, anon, authenticated;

-- The installments, payment and total interest of terms, without saving
-- anything. terms: { kind, price, downPayment, fees, annualRateBps,
-- termMonths, balloon, startsOn, firstDueOn }; money is minor units.
create or replace function ${fn("quote_financing")}(tenant ${idType}, terms jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms jsonb := coalesce(quote_financing.terms, '{}'::jsonb);${termsDeclare}
begin
  if not ${can("quote_financing.tenant", read)} then
    ${forbidden("not allowed to read financing")}
  end if;${readTerms("v_terms")}
  return jsonb_build_object('kind', v_kind, 'principal', v_principal::text, 'payment', (v_schedule -> 0 ->> 'amount'),
    'balloon', v_balloon::text, 'firstDueOn', v_first,
    'totalInterest', (select sum((s ->> 'interest')::bigint) from jsonb_array_elements(v_schedule) s)::text,
    'totalPayable', (v_down + (select sum((s ->> 'amount')::bigint) from jsonb_array_elements(v_schedule) s)
      + case when v_kind in ('loan', 'hire_purchase') then 0 else v_balloon end)::text,
    'installments', v_schedule);
end;
$$;
${userGrant(`${fn("quote_financing")}(${idType}, jsonb)`)}

-- Creates a draft agreement with its schedule. terms: the quote_financing
-- terms plus { assetId, title, usageAllowance (a year), usageUnit,
-- excessPrice, currency, metadata }. fields: the extra columns to set.
${extra.drop(fn("create_financing_agreement"), `${idType}, text, text, jsonb`)}
create or replace function ${fn("create_financing_agreement")}(tenant ${idType}, party_type text, party_id text, terms jsonb${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_terms jsonb := coalesce(create_financing_agreement.terms, '{}'::jsonb);${termsDeclare}
  v_asset uuid;
  v_asset_name text;
  v_row ${agreements}%rowtype;
begin
  if not ${can("create_financing_agreement.tenant", manage)} then
    ${forbidden("not allowed to manage financing")}
  end if;
  if create_financing_agreement.party_type is null or create_financing_agreement.party_id is null
    or not ${subjectInTenant(ctx, "create_financing_agreement.party_type", "create_financing_agreement.party_id", "create_financing_agreement.tenant")} then
    ${invalid("FINANCING_PARTY_INVALID", "the borrower is unknown or not in this organization")}
  end if;
  begin
    v_asset := nullif(v_terms ->> 'assetId', '')::uuid;
  exception
    when invalid_text_representation then
      ${invalid("FINANCING_ASSET_INVALID", "the asset is unknown or not in this organization")}
  end;
  if v_asset is not null then
    ${loadRecordUnguarded(
      `select a.${as("name")} into v_asset_name from ${assets.table("assets")} a
      where a.${as("id")} = v_asset and a.${as("tenant")} = create_financing_agreement.tenant;`,
      invalid(
        "FINANCING_ASSET_INVALID",
        "the asset is unknown or not in this organization",
      ),
      "organization argument",
      4,
    )}
  end if;
  if coalesce(v_terms ->> 'currency', '') !~ '^[A-Z]{3}$' then
    ${invalid("FINANCING_TERMS_INVALID", "currency must be a three-letter currency code")}
  end if;${readTerms("v_terms")}
  if v_kind <> 'loan' and v_asset is null then
    ${invalid("FINANCING_ASSET_INVALID", "hire purchase and leases finance an asset")}
  end if;
  begin
    insert into ${agreements} (${g("tenant")}, ${g("asset")}, ${g("partyType")}, ${g("partyId")}, ${g("title")}, ${g("kind")}, ${g("currency")},
      ${g("price")}, ${g("downPayment")}, ${g("fees")}, ${g("principal")}, ${g("annualRateBps")}, ${g("termMonths")}, ${g("balloon")}, ${g("payment")},
      ${g("startsOn")}, ${g("firstDueOn")}, ${g("usageAllowance")}, ${g("usageUnit")}, ${g("excessPrice")}, ${g("metadata")}, ${g("createdBy")})
    values (create_financing_agreement.tenant, v_asset, create_financing_agreement.party_type, create_financing_agreement.party_id,
      coalesce(nullif(trim(v_terms ->> 'title'), ''), left(coalesce(v_asset_name, 'Loan'), 180) || ' ' || replace(v_kind, '_', ' ')),
      v_kind, v_terms ->> 'currency', v_price, v_down, v_fees, v_principal, v_rate, v_term, v_balloon, (v_schedule -> 0 ->> 'amount')::bigint,
      v_starts, v_first, (v_terms ->> 'usageAllowance')::numeric, nullif(v_terms ->> 'usageUnit', ''),
      coalesce((v_terms ->> 'excessPrice')::bigint, 0), coalesce(v_terms -> 'metadata', '{}'::jsonb), auth.uid())
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      ${invalid("FINANCING_TERMS_INVALID", "a usage allowance and an excess price are zero or more")}
  end;${writeExtraColumns(agreements, extras, "create_financing_agreement.fields", `x.${g("id")} = v_row.${g("id")}`, "v_row")}
  insert into ${installments} (${i("tenant")}, ${i("agreement")}, ${i("sequence")}, ${i("kind")}, ${i("dueOn")}, ${i("amount")}, ${i("principal")}, ${i("interest")}, ${i("balanceAfter")})
  select v_row.${g("tenant")}, v_row.${g("id")}, (s ->> 'sequence')::integer, s ->> 'kind', (s ->> 'dueOn')::date, (s ->> 'amount')::bigint,
    (s ->> 'principal')::bigint, (s ->> 'interest')::bigint, (s ->> 'balanceAfter')::bigint
  from jsonb_array_elements(v_schedule) s;
  ${agreementRecord("financing_agreement.created", "v_row", "created a financing agreement")}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("create_financing_agreement")}(${idType}, text, text, jsonb${extra.type})`)}

-- Starts a draft agreement: the amount financed goes on the agreement's
-- principal account, against the amount paid out (price less the down
-- payment) and the financed fees as income. start_meter is the asset's
-- odometer or hour meter, for an operating lease's usage allowance.
-- @bsb-human-only
create or replace function ${fn("activate_financing_agreement")}(agreement_id uuid, start_meter numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
begin${getAgreement("activate_financing_agreement.agreement_id", manage, true)}
  if v_row.${g("status")} <> 'draft' then
    ${statusInvalid("only a draft agreement can be activated")}
  end if;
  perform ${post(
    "v_row",
    "financing.funded",
    [
      [principalAccount("v_row"), `v_row.${g("principal")}`],
      [
        sharedAccount("v_row", "funded", "Financing paid out"),
        `-(v_row.${g("price")} - v_row.${g("downPayment")})`,
      ],
      [
        sharedAccount("v_row", "income", "Financing income"),
        `-v_row.${g("fees")}`,
      ],
    ],
    "'Amount financed'",
    `'financing.funded:' || v_row.${g("id")}::text`,
  )};
  update ${agreements} x set ${g("status")} = 'active', ${g("activatedAt")} = now(),
      ${g("startMeter")} = activate_financing_agreement.start_meter, ${g("updatedAt")} = now()
    where x.${g("id")} = v_row.${g("id")}
    returning * into v_row;
  ${agreementRecord("financing_agreement.activated", "v_row", "activated a financing agreement")}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("activate_financing_agreement")}(uuid, numeric)`)}

-- Posts every scheduled installment of an active agreement due on or before
-- through (default today), up to max_rows: what is due moves out of the
-- principal and into interest income. Each installment posts once. Without a
-- tenant it runs for every organization and needs the service role, so a
-- scheduled job can call it.
-- @bsb-human-only
create or replace function ${fn("post_due_installments")}(tenant ${idType} default null, through date default null, max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_through date := coalesce(post_due_installments.through, current_date);
  v_max integer := ${pageSize("post_due_installments.max_rows", 500, 5000)};
  v_count integer := 0;
  v_row ${agreements}%rowtype;
  v_inst ${installments}%rowtype;
  v_tx uuid;
begin
  if post_due_installments.tenant is null then
    if not ${SERVICE_CALLER} then
      ${forbidden("posting installments for every organization needs the service role")}
    end if;
  elsif not ${can("post_due_installments.tenant", manage)} then
    ${forbidden("not allowed to manage financing")}
  end if;
  for v_inst in
    select y.* from ${installments} y
    join ${agreements} x on x.${g("id")} = y.${i("agreement")}
    where y.${i("status")} = 'scheduled' and y.${i("dueOn")} <= v_through and x.${g("status")} = 'active'
      and (post_due_installments.tenant is null or y.${i("tenant")} = post_due_installments.tenant)
    order by y.${i("dueOn")}, y.${i("agreement")}, y.${i("sequence")}
    limit v_max
    for update of y skip locked
  loop
    select * into v_row from ${agreements} x where x.${g("id")} = v_inst.${i("agreement")};${postInstallment}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("post_due_installments")}(${idType}, date, integer)`)}

-- Records a payment from the borrower against what is due. With a reference
-- a second call returns the first payment.
create or replace function ${fn("record_financing_payment")}(agreement_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${agreements}%rowtype;
  v_key text;
  v_tx uuid;
begin${getAgreement("record_financing_payment.agreement_id", manage)}
  if v_row.${g("status")} = 'draft' then
    ${statusInvalid("a draft agreement takes no payments")}
  end if;
  if record_financing_payment.amount is null or record_financing_payment.amount <= 0 then
    ${invalid("FINANCING_PAYMENT_INVALID", "a payment is more than zero minor units")}
  end if;
  v_key := case when nullif(trim(record_financing_payment.reference), '') is not null
    then 'financing.payment:' || v_row.${g("id")}::text || ':' || trim(record_financing_payment.reference) end;
  select x.${lt("id")} into v_tx from ${ledger.table("transactions")} x
    where x.${lt("tenant")} = v_row.${g("tenant")} and x.${lt("key")} = v_key;
  if v_tx is null then
    v_tx := ${ledger.fn("ledger_post")}(v_row.${g("tenant")}, 'financing.payment',
      jsonb_build_array(
        jsonb_build_object('account', ${sharedAccount("v_row", "cash", "Financing cash")}, 'amount', record_financing_payment.amount),
        jsonb_build_object('account', ${receivableAccount("v_row")}, 'amount', -record_financing_payment.amount)),
      'financing', v_row.${g("id")}::text, 'Payment', v_key, record_financing_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object(${agreementKey}, v_row.${g("id")}, 'reference', nullif(trim(record_financing_payment.reference), ''))),
      memo_key => 'financing.payment', memo_params => '{}'::jsonb);
    ${ctx.record({
      type: "financing_agreement.paid",
      payload: `jsonb_build_object('organizationId', v_row.${g("tenant")}, 'id', v_row.${g("id")}, 'transactionId', v_tx, 'amount', record_financing_payment.amount::text, 'currency', v_row.${g("currency")})`,
      subject: `'financing-agreements/' || v_row.${g("id")}::text`,
      tenant: `v_row.${g("tenant")}`,
      audit: {
        category: "billing",
        targetType: "financing_agreement",
        recordId: `v_row.${g("id")}::text`,
        targetLabel: `v_row.${g("title")}`,
        summary: `'recorded a financing payment'`,
      },
    })}
  end if;
  return jsonb_build_object('transactionId', v_tx, 'agreementId', v_row.${g("id")}, 'amount', record_financing_payment.amount::text,
    'currency', v_row.${g("currency")}, 'balanceDue', ${balanceDue("v_row")}::text);
end;
$$;
${userGrant(`${fn("record_financing_payment")}(uuid, bigint, timestamptz, text)`)}

-- What it takes to pay an active agreement off on payoff_on (default today):
-- what is due and unpaid, the principal outstanding once the installments
-- due by then are posted, the interest accrued since the last of them (on a
-- 365-day year), and a fee.
create or replace function ${fn("quote_financing_payoff")}(agreement_id uuid, payoff_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
  v_on date := coalesce(quote_financing_payoff.payoff_on, current_date);
  v_due_unposted bigint;
  v_principal_unposted bigint;
  v_since date;
  v_outstanding bigint;
  v_accrued bigint;
  v_arrears bigint;
begin${getAgreement("quote_financing_payoff.agreement_id", read)}
  if v_row.${g("status")} <> 'active' then
    ${statusInvalid("only an active agreement can be paid off")}
  end if;
  if coalesce(quote_financing_payoff.fee, 0) < 0 then
    ${invalid("FINANCING_TERMS_INVALID", "a payoff fee is zero or more")}
  end if;
  select coalesce(sum(y.${i("amount")}), 0), coalesce(sum(y.${i("principal")}), 0) into v_due_unposted, v_principal_unposted
    from ${installments} y where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} = 'scheduled' and y.${i("dueOn")} <= v_on;
  select coalesce(max(y.${i("dueOn")}), v_row.${g("startsOn")}) into v_since
    from ${installments} y where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} <> 'cancelled' and y.${i("dueOn")} <= v_on;
  v_outstanding := ${outstanding("v_row")} - v_principal_unposted;
  v_arrears := ${balanceDue("v_row")} + v_due_unposted;
  v_accrued := round(v_outstanding * v_row.${g("annualRateBps")} / 10000.0 * greatest(v_on - v_since, 0) / 365.0);
  return jsonb_build_object('agreementId', v_row.${g("id")}, 'payoffOn', v_on, 'currency', v_row.${g("currency")},
    'arrears', v_arrears::text, 'outstandingPrincipal', v_outstanding::text, 'accruedInterest', v_accrued::text,
    'fee', coalesce(quote_financing_payoff.fee, 0)::text,
    'total', (v_arrears + v_outstanding + v_accrued + coalesce(quote_financing_payoff.fee, 0))::text);
end;
$$;
${userGrant(`${fn("quote_financing_payoff")}(uuid, date, bigint)`)}

-- Pays an active agreement off early on settles_on (default today): the
-- installments due by then post, the outstanding principal, the accrued
-- interest and the fee become due at once, and the rest of the schedule is
-- cancelled. Record the borrower's payment with record_financing_payment.
-- @bsb-human-only
create or replace function ${fn("settle_financing_agreement")}(agreement_id uuid, settles_on date default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
  v_inst ${installments}%rowtype;
  v_on date := coalesce(settle_financing_agreement.settles_on, current_date);
  v_quote jsonb;
  v_outstanding bigint;
  v_accrued bigint;
  v_fee bigint := coalesce(settle_financing_agreement.fee, 0);
  v_tx uuid;
begin${getAgreement("settle_financing_agreement.agreement_id", manage, true)}
  v_quote := ${fn("quote_financing_payoff")}(v_row.${g("id")}, v_on, v_fee);
  for v_inst in
    select * from ${installments} y where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} = 'scheduled' and y.${i("dueOn")} <= v_on
    order by y.${i("sequence")} for update
  loop${postInstallment}
  end loop;
  update ${installments} y set ${i("status")} = 'cancelled' where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} = 'scheduled';
  v_outstanding := (v_quote ->> 'outstandingPrincipal')::bigint;
  v_accrued := (v_quote ->> 'accruedInterest')::bigint;
  if v_outstanding + v_accrued + v_fee > 0 then
    perform ${post(
      "v_row",
      "financing.settlement",
      [
        [receivableAccount("v_row"), "v_outstanding + v_accrued + v_fee"],
        [principalAccount("v_row"), "-v_outstanding"],
        [
          sharedAccount("v_row", "income", "Financing income"),
          "-(v_accrued + v_fee)",
        ],
      ],
      "'Early settlement'",
      `'financing.settlement:' || v_row.${g("id")}::text`,
    )};
  end if;
  update ${agreements} x set ${g("status")} = 'settled', ${g("endedOn")} = v_on, ${g("endReason")} = 'Settled early', ${g("updatedAt")} = now()
    where x.${g("id")} = v_row.${g("id")}
    returning * into v_row;
  ${agreementRecord("financing_agreement.settled", "v_row", "settled a financing agreement")}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("settle_financing_agreement")}(uuid, date, bigint)`)}

-- Ends an agreement whose installments have all posted. A loan or hire
-- purchase is repaid (and the asset is the borrower's). A lease ends with
-- the residual value bought by the lessee when purchase, or the asset
-- returned at that value; with end_meter, usage past the yearly allowance
-- over the term is charged at the excess price.
-- @bsb-human-only
create or replace function ${fn("complete_financing_agreement")}(agreement_id uuid, end_meter numeric default null, purchase boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${agreements}%rowtype;
  v_left bigint;
  v_excess numeric;
  v_charge bigint;
begin${getAgreement("complete_financing_agreement.agreement_id", manage, true)}
  if v_row.${g("status")} <> 'active' then
    ${statusInvalid("only an active agreement can be completed")}
  end if;
  if exists (select 1 from ${installments} y where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} = 'scheduled') then
    ${statusInvalid("installments are still scheduled; post them or settle the agreement")}
  end if;
  if complete_financing_agreement.end_meter is not null and v_row.${g("startMeter")} is not null
    and complete_financing_agreement.end_meter < v_row.${g("startMeter")} then
    ${invalid("FINANCING_TERMS_INVALID", "the meter reads less than at the start")}
  end if;
  v_left := ${outstanding("v_row")};
  if v_left > 0 then
    if v_row.${g("kind")} in ('loan', 'hire_purchase') or coalesce(complete_financing_agreement.purchase, false) then
      perform ${post(
        "v_row",
        "financing.residual",
        [
          [receivableAccount("v_row"), "v_left"],
          [principalAccount("v_row"), "-v_left"],
        ],
        "'Residual value'",
        `'financing.residual:' || v_row.${g("id")}::text`,
      )};
    else
      perform ${post(
        "v_row",
        "financing.residual",
        [
          [
            sharedAccount("v_row", "returned", "Financed assets returned"),
            "v_left",
          ],
          [principalAccount("v_row"), "-v_left"],
        ],
        "'Residual value'",
        `'financing.residual:' || v_row.${g("id")}::text`,
      )};
    end if;
  end if;
  v_excess := complete_financing_agreement.end_meter - v_row.${g("startMeter")} - v_row.${g("usageAllowance")} * v_row.${g("termMonths")} / 12.0;
  if v_row.${g("excessPrice")} > 0 and v_excess > 0 then
    v_charge := round(v_excess * v_row.${g("excessPrice")});
    perform ${post(
      "v_row",
      "financing.excess_usage",
      [
        [receivableAccount("v_row"), "v_charge"],
        [sharedAccount("v_row", "income", "Financing income"), "-v_charge"],
      ],
      "'Usage past the allowance'",
      `'financing.excess_usage:' || v_row.${g("id")}::text`,
      "null",
      "jsonb_build_object('excess', v_excess)",
    )};
  end if;
  update ${agreements} x set ${g("status")} = 'completed', ${g("endMeter")} = complete_financing_agreement.end_meter, ${g("endedOn")} = current_date,
      ${g("endReason")} = case when x.${g("kind")} in ('loan', 'hire_purchase') then 'Repaid'
        when coalesce(complete_financing_agreement.purchase, false) then 'Purchased' else 'Returned' end,
      ${g("updatedAt")} = now()
    where x.${g("id")} = v_row.${g("id")}
    returning * into v_row;
  ${agreementRecord("financing_agreement.completed", "v_row", "completed a financing agreement")}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("complete_financing_agreement")}(uuid, numeric, boolean)`)}

-- Ends an agreement before its term. A draft ends without touching the
-- ledger. An active agreement (a default, a repossession) cancels the rest
-- of the schedule and calls in the outstanding principal: it becomes due.
-- @bsb-human-only
create or replace function ${fn("terminate_financing_agreement")}(agreement_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${agreements}%rowtype;
  v_left bigint;
begin${getAgreement("terminate_financing_agreement.agreement_id", manage, true)}
  if v_row.${g("status")} not in ('draft', 'active') then
    ${statusInvalid("this agreement has already ended")}
  end if;
  update ${installments} y set ${i("status")} = 'cancelled' where y.${i("agreement")} = v_row.${g("id")} and y.${i("status")} = 'scheduled';
  if v_row.${g("status")} = 'active' then
    v_left := ${outstanding("v_row")};
    if v_left > 0 then
      perform ${post(
        "v_row",
        "financing.called_in",
        [
          [receivableAccount("v_row"), "v_left"],
          [principalAccount("v_row"), "-v_left"],
        ],
        "'Outstanding principal called in'",
        `'financing.called_in:' || v_row.${g("id")}::text`,
      )};
    end if;
  end if;
  update ${agreements} x set ${g("status")} = 'terminated', ${g("endedOn")} = current_date,
      ${g("endReason")} = nullif(trim(terminate_financing_agreement.reason), ''), ${g("updatedAt")} = now()
    where x.${g("id")} = v_row.${g("id")}
    returning * into v_row;
  ${agreementRecord("financing_agreement.ended", "v_row", "terminated a financing agreement")}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("terminate_financing_agreement")}(uuid, text)`)}

create or replace function ${fn("get_financing_agreement")}(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
begin${getAgreement("get_financing_agreement.agreement_id", read)}
  return ${agreementJson("v_row")};
end;
$$;
${userGrant(`${fn("get_financing_agreement")}(uuid)`)}

-- Agreements, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_financing_agreements")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_financing_agreements.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(agreementList)}
begin
  if not ${can("list_financing_agreements.tenant", read)} then
    ${forbidden("not allowed to read financing")}
  end if;
  ${listBody(agreementList)}
end;
$$;
${userGrant(`${fn("list_financing_agreements")}(${idType}, jsonb)`)}

-- An agreement's schedule, in order.
create or replace function ${fn("list_financing_installments")}(agreement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
begin${getAgreement("list_financing_installments.agreement_id", read)}
  return (
    select coalesce(jsonb_agg(${installmentJson("y")} order by y.${i("sequence")}), '[]'::jsonb)
    from ${installments} y where y.${i("agreement")} = v_row.${g("id")}
  );
end;
$$;
${userGrant(`${fn("list_financing_installments")}(uuid)`)}
`;
}
