import type { BlockSqlContext, ExtraColumn } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { bookSource } from "../accounting-sources-sql.ts";
import { archivedListFilter } from "../archive-sql.ts";
import {
  filterAny,
  filterFlag,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import {
  loadRecordUnguarded,
  recordGuard,
  whenUntouched,
} from "../record-guard.ts";
import {
  endedSessionCheck,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  insertExtraColumns,
  pageSize,
  raise,
  SERVICE_CALLER,
  updateExtraColumns,
  userGrant,
  conflict,
} from "../shared.ts";
import { policyOf, policySnapshot } from "./approvals-policies.ts";
import { managerDecides } from "./direct-approver.ts";
import {
  expenseApprovals,
  expensesStandalone,
} from "./expenses-standalone-policy.ts";
import { expenseKey, expenseStandaloneSql } from "./expenses-standalone.ts";
import { expenseReportGuardSql } from "./expenses-write-guard.ts";
import { moduleOperations, OPERATIONS } from "./permissions-model.ts";

/** Reports the expenses block submits to approvals. */
export const EXPENSE_REPORT_SUBJECT = "expense_report";

/** The keys the report reads return next to the extra columns. */
export const EXPENSE_REPORT_RESERVED = ["fields"] as const;

const expenseCategoryExtras = (ctx: BlockSqlContext): readonly ExtraColumn[] =>
  ctx.extraColumns("categories", ["fields"]);

/** One approver step: anyone with the approve permission. */
export function expensePolicy(ctx: BlockSqlContext): string {
  const policy = policyOf(
    EXPENSE_REPORT_SUBJECT,
    "approve",
    {
      steps: [
        {
          approvers: {
            permission: ctx.permissionKey(
              "approve",
              OPERATIONS["expenses.approve"],
            ),
          },
        },
      ],
    },
    "blocks.expenses",
  );

  return policySnapshot(policy);
}

/** The expenses module's functions. */
export function expensesFunctions(ctx: BlockSqlContext): string {
  const approvals = expenseApprovals(ctx) ? ctx.of("approvals") : undefined;
  const standalone = expensesStandalone(ctx);
  const ledger = standalone ? undefined : ctx.of("ledger");

  const rejections =
    approvals === undefined && ctx.has("reports", "rejectedAt");

  const categories = ctx.table("categories");
  const reports = standalone ? "" : ctx.table("reports");
  const lines = standalone ? "" : ctx.table("lines");
  const k = (column: string): string => ctx.col("categories", column);
  const keyed = ctx.has("categories", "key");

  const categoryKey = (row: string): string =>
    keyed ? `${row}.${k("key")}` : `${row}.${k("id")}::text`;

  const categoryExtras = expenseCategoryExtras(ctx);
  const r = (column: string): string => ctx.col("reports", column);
  const x = (column: string): string => ctx.col("lines", column);
  const ar = approvals?.table("requests") ?? "";

  const a = (column: string): string =>
    approvals?.col("requests", column) ?? "";

  const approvalVar =
    approvals === undefined ? "" : `\n  v_approval ${ar}%rowtype;`;

  const loadApproval =
    approvals === undefined
      ? ""
      : `\n  select * into v_approval from ${ar} p where p.${a("id")} = v_row.${r("approval")};`;

  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;

  const extras = standalone
    ? []
    : ctx.extraColumns("reports", EXPENSE_REPORT_RESERVED);

  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("expenses");
  const read = ctx.permission("read", ops.read);
  const submit = ctx.permission("submit", ops.submit);
  const manage = ctx.permission("manage", ops.manage);
  const policy = approvals === undefined ? "" : expensePolicy(ctx);
  const approve = ctx.permission("approve", ops.approve);

  const attachments =
    ctx.installed("attachments") && ctx.of("attachments").mode !== "custom"
      ? ctx.of("attachments")
      : undefined;

  const lineType =
    ctx.resolved.entities["expense_line"]?.to.singular ?? "expense_line";

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("EXPENSES_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  // A column of row, or null when the app maps it to null.
  const or = (table: string, row: string, logical: string): string =>
    ctx.has(table, logical) ? `${row}.${ctx.col(table, logical)}` : "null";

  // ", <column>" for an insert's column list, when the column exists.
  const also = (table: string, logical: string): string =>
    ctx.has(table, logical) ? `, ${ctx.col(table, logical)}` : "";

  // ", <column> = <value>" for an update, when the column exists.
  const alsoSet = (table: string, logical: string, value: string): string =>
    ctx.has(table, logical) ? `, ${ctx.col(table, logical)} = ${value}` : "";

  // Refuses dimensions that aren't an object, or that the table can't keep.
  const dimensionsCheck = (call: string): string =>
    ctx.has("lines", "dimensions")
      ? `
  if ${call}.dimensions is not null and jsonb_typeof(${call}.dimensions) not in ('object', 'null') then
    ${invalid("EXPENSE_LINE_INVALID", "dimensions is an object of dimension keys and value codes")}
  end if;`
      : `
  if ${call}.dimensions is not null and ${call}.dimensions <> '{}'::jsonb and ${call}.dimensions <> 'null'::jsonb then
    ${invalid("EXPENSE_DIMENSIONS_UNSUPPORTED", "this expense lines table has no dimensions column")}
  end if;`;

  // Refuses a non-null argument the table has no column for.
  const unsupported = (
    table: string,
    logical: string,
    arg: string,
    code: string,
    message: string,
  ): string =>
    ctx.has(table, logical)
      ? ""
      : `
  if ${arg} is not null then
    ${invalid(code, message)}
  end if;`;

  const limits = ctx.has("categories", "limitAmount");
  const thresholds = ctx.has("categories", "receiptOver");

  const status = (row: string, approval: string): string =>
    approvals === undefined
      ? `(case when ${row}.${r("cancelledAt")} is not null then 'cancelled' when ${row}.${r("reimbursedAt")} is not null then 'reimbursed' when ${row}.${r("approvedAt")} is not null then 'approved'${rejections ? ` when ${row}.${r("rejectedAt")} is not null then 'rejected'` : ""} when ${row}.${r("submittedAt")} is not null then 'submitted' else 'draft' end)`
      : `(case when ${row}.${r("cancelledAt")} is not null then 'cancelled' when ${row}.${r("reimbursedAt")} is not null then 'reimbursed' when ${row}.${r("approvedAt")} is not null then 'approved' when ${approval}.${a("status")} = 'pending' then 'submitted' when ${approval}.${a("status")} in ('rejected', 'expired') then 'rejected' else 'draft' end)`;

  const decide = (): string => `
-- Approves or rejects a submitted report without the approvals block: the
-- service role, or a member with the approve permission who doesn't own it.
-- Approval books it like a final approval; a rejected report can change and
-- go in again. The service role names the user it decides for in decided_by.
drop function if exists ${fn("decide_expense_report")}(uuid, boolean, text);
create or replace function ${fn("decide_expense_report")}(report_id uuid, approved boolean, note text default null, decided_by uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;
begin${getReport("decide_expense_report.report_id", true)}
  if not (${SERVICE_CALLER} or ((${ctx.can("tenant", `v_row.${r("tenant")}`, approve)}${managerDecides(
    ctx,
    "blocks.expenses.options",
    { requester: `v_row.${r("user")}`, tenant: `v_row.${r("tenant")}` },
  )}) and v_row.${r("user")} is distinct from auth.uid())) then
    ${forbidden("not allowed to decide this expense report")}
  end if;
  if decide_expense_report.decided_by is not null and (not ${SERVICE_CALLER} and decide_expense_report.decided_by is distinct from auth.uid()
    or decide_expense_report.decided_by = v_row.${r("user")}) then
    ${forbidden("only the service role decides for another user, never for the owner")}
  end if;
  if ${status("v_row", "")} <> 'submitted' then
    ${conflict("EXPENSE_REPORT_LOCKED", "only a submitted report is decided")}
  end if;
  if decide_expense_report.approved is null then
    ${invalid("EXPENSE_REPORT_INVALID", "approved must be true or false")}
  end if;
  if decide_expense_report.approved then
    perform ${fn("approve_expense_report")}(v_row.${r("id")});
    update ${reports} x set ${r("updatedAt")} = now()${alsoSet("reports", "decidedBy", "coalesce(decide_expense_report.decided_by, auth.uid())")}${alsoSet("reports", "decisionNote", "nullif(trim(decide_expense_report.note), '')")}
      where x.${r("id")} = v_row.${r("id")}
      returning * into v_row;
  else${
    rejections
      ? `
    update ${reports} x set ${r("rejectedAt")} = now(), ${r("updatedAt")} = now()${alsoSet("reports", "decidedBy", "coalesce(decide_expense_report.decided_by, auth.uid())")}${alsoSet("reports", "decisionNote", "nullif(trim(decide_expense_report.note), '')")}
      where x.${r("id")} = v_row.${r("id")}
      returning * into v_row;
    ${reportRecord("expense_report.rejected", "rejected an expense report")}`
      : `
    ${fail("EXPENSE_REJECTION_UNSUPPORTED", "this expense reports table has no rejected_at column", "22023")}`
  }
  end if;
  return ${reportJson("v_row", "")};
end;
$$;
${userGrant(`${fn("decide_expense_report")}(uuid, boolean, text, uuid)`)}
`;

  const total = (row: string): string =>
    `coalesce((select sum(y.${x("amount")}) from ${lines} y where y.${x("report")} = ${row}.${r("id")}), 0)`;

  const categoryRecord = (type: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${k("tenant")}, 'id', v_row.${k("id")}, 'key', ${categoryKey("v_row")})`,
      subject: `'expense-categories/' || v_row.${k("id")}::text`,
      tenant: `v_row.${k("tenant")}`,
      audit: {
        category: "data",
        targetType: "expense_category",
        recordId: `v_row.${k("id")}::text`,
        summary: `'${summary}'`,
      },
    });

  const categoryJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${k("id")}, 'organizationId', ${row}.${k("tenant")}, 'key', ${categoryKey(row)}, 'name', ${row}.${k("name")}, 'currency', ${or("categories", row, "currency")}, 'limitAmount', ${or("categories", row, "limitAmount")}::text, 'receiptOver', ${or("categories", row, "receiptOver")}::text, 'archivedAt', ${row}.${k("archivedAt")}, 'createdAt', ${row}.${k("createdAt")}, 'updatedAt', ${row}.${k("updatedAt")}${extraFieldsJson(row, categoryExtras)})`;

  const categoryIdKey = {
    expr: `c.${k("id")}`,
    dir: "asc",
    type: "uuid",
  } as const;

  const categoryNameKeys = [
    { expr: `lower(c.${k("name")})`, dir: "asc", type: "text" },
    categoryIdKey,
  ] as const;

  const categoryPage = {
    name: "page_expense_categories",
    from: categories,
    alias: "c",
    where: [
      `c.${k("tenant")} = page_expense_categories.tenant`,
      archivedListFilter("c", k("archivedAt")),
      filterAny("currency", or("categories", "c", "currency")),
      `(v_search is null or c.${k("name")} ilike v_search)`,
    ],
    keys: categoryNameKeys,
    sorts: {
      name: categoryNameKeys,
      createdAt: [
        { expr: `c.${k("createdAt")}`, dir: "desc", type: "timestamptz" },
        categoryIdKey,
      ],
    },
    facets: { currency: `coalesce(${or("categories", "c", "currency")}, '')` },
    rowJson: categoryJson("c"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => invalid("EXPENSE_CATEGORY_INVALID", message),
  } as const;

  const receipts = (line: string): string =>
    attachments === undefined
      ? "0"
      : `(select count(*) from ${attachments.table("attachments")} t where t.${attachments.col("attachments", "subjectType")} = ${sqlString(lineType)} and t.${attachments.col("attachments", "subjectId")} = ${line}.${x("id")}::text and t.${attachments.col("attachments", "uploadedAt")} is not null and t.${attachments.col("attachments", "status")} <> 'infected')`;

  // The findings of one spend policy rule, as one branch of a union.
  const findings = [
    ...(limits
      ? [
          `select 1 as ord, min(l.${x("createdAt")}) as at, jsonb_build_object('kind', 'limit', 'categoryId', c.${k("id")}, 'category', c.${k("name")},
        'limit', c.${k("limitAmount")}::text, 'total', sum(l.${x("amount")})::text, 'currency', c.${k("currency")}) as v
      from ${lines} l join ${categories} c on c.${k("id")} = l.${x("category")}
      where l.${x("report")} = expense_report_violations.report_id and c.${k("limitAmount")} is not null
      group by c.${k("id")}
      having sum(l.${x("amount")}) > c.${k("limitAmount")}`,
        ]
      : []),
    ...(thresholds
      ? [
          `select 2${limits ? "" : " as ord"}, l.${x("createdAt")}${limits ? "" : " as at"}, jsonb_build_object('kind', 'receipt', 'lineId', l.${x("id")}, 'categoryId', c.${k("id")}, 'category', c.${k("name")},
        'receiptOver', c.${k("receiptOver")}::text, 'amount', l.${x("amount")}::text, 'currency', c.${k("currency")})${limits ? "" : " as v"}
      from ${lines} l join ${categories} c on c.${k("id")} = l.${x("category")}
      where l.${x("report")} = expense_report_violations.report_id and c.${k("receiptOver")} is not null
        and l.${x("amount")} > c.${k("receiptOver")} and ${receipts("l")} = 0`,
        ]
      : []),
  ];

  const lineJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${x("id")}, 'reportId', ${row}.${x("report")}, 'categoryId', ${row}.${x("category")}, 'spentOn', ${row}.${x("spentOn")}, 'description', ${row}.${x("description")}, 'merchant', ${or("lines", row, "merchant")}, 'dimensions', ${ctx.has("lines", "dimensions") ? `${row}.${x("dimensions")}` : "'{}'::jsonb"}, 'amount', ${row}.${x("amount")}::text, 'currency', (select rc.${r("currency")} from ${reports} rc where rc.${r("id")} = ${row}.${x("report")}), 'receipts', ${receipts(row)}, 'createdAt', ${row}.${x("createdAt")}, 'updatedAt', ${row}.${x("updatedAt")})`;

  const reportJson = (row: string, approval: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'userId', ${row}.${r("user")}, 'title', ${row}.${r("title")}, 'currency', ${row}.${r("currency")}, 'note', ${or("reports", row, "note")}, 'status', ${status(row, approval)}, 'total', ${total(row)}::text, 'approvalId', ${or("reports", row, "approval")}, 'submittedAt', ${row}.${r("submittedAt")}, 'approvedAt', ${row}.${r("approvedAt")}, 'approvalTransactionId', ${or("reports", row, "approvalTransaction")}, 'reimbursedAt', ${row}.${r("reimbursedAt")}, 'reimbursementTransactionId', ${or("reports", row, "reimbursement")}, 'cancelledAt', ${row}.${r("cancelledAt")}, 'createdAt', ${row}.${r("createdAt")}, 'updatedAt', ${row}.${r("updatedAt")}${extraFieldsJson(row, extras)},
      'lines', (select coalesce(jsonb_agg(${lineJson("l")} order by l.${x("spentOn")}, l.${x("createdAt")}), '[]'::jsonb) from ${lines} l where l.${x("report")} = ${row}.${r("id")}))`;

  // The approval request joins through a scalar subquery so the page reads one
  // row per report whatever the approvals block is.
  const viaApproval = (expr: (approval: string) => string): string =>
    approvals === undefined
      ? expr("")
      : `(select ${expr("ap")} from (values (1)) d(n) left join ${ar} ap on ap.${a("id")} = x.${r("approval")})`;

  const reportIdKey = {
    expr: `x.${r("id")}`,
    dir: "asc",
    type: "uuid",
  } as const;

  const reportCreatedKeys = [
    { expr: `x.${r("createdAt")}`, dir: "desc", type: "timestamptz" },
    reportIdKey,
  ] as const;

  const reportStatus = viaApproval((approval) => status("x", approval));

  const reportPage = {
    name: "page_expense_reports",
    from: reports,
    alias: "x",
    where: [
      `x.${r("tenant")} = page_expense_reports.tenant`,
      `((v_reader and not ${filterFlag("mine")}) or x.${r("user")} = auth.uid())`,
      filterAny("userId", `x.${r("user")}::text`),
      filterAny("status", reportStatus),
      filterAny("currency", `x.${r("currency")}`),
      `(v_search is null or x.${r("title")} ilike v_search)`,
    ],
    keys: reportCreatedKeys,
    sorts: {
      createdAt: reportCreatedKeys,
      title: [
        { expr: `lower(x.${r("title")})`, dir: "asc", type: "text" },
        reportIdKey,
      ],
    },
    facets: { status: reportStatus, currency: `x.${r("currency")}` },
    rowJson: viaApproval((approval) => reportJson("x", approval)),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => invalid("EXPENSE_REPORT_INVALID", message),
  } as const;

  const reportRecord = (
    type: string,
    summary: string,
    extra = "",
    category: "billing" | "data" = "data",
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${r("tenant")}, 'id', v_row.${r("id")}, 'userId', v_row.${r("user")}, 'status', ${status("v_row", "v_approval")}, 'total', ${total("v_row")}::text, 'currency', v_row.${r("currency")}${extra})`,
      subject: `'expense-reports/' || v_row.${r("id")}::text`,
      tenant: `v_row.${r("tenant")}`,
      audit: {
        category,
        targetType: "expense_report",
        recordId: `v_row.${r("id")}::text`,
        targetLabel: `v_row.${r("title")}`,
        summary: `'${summary}'`,
      },
    });

  const account = (
    tenant: string,
    kind: string,
    code: string,
    name: string,
    currency: string,
    holder: string,
    owner: string,
  ): string =>
    `${ledger?.fn("ledger_account_for") ?? ""}(${tenant}, ${kind}, ${code}, ${name}, ${currency}::text, 0::smallint, ${holder}, ${owner}, true, ${read}, 'expenses', null)`;

  const payableAccount = (row: string): string =>
    account(
      `${row}.${r("tenant")}`,
      "'expense_payable'",
      `'expenses:payable:' || ${row}.${r("user")}::text || ':' || ${row}.${r("currency")}`,
      `'Expenses owed ' || ${row}.${r("currency")}`,
      `${row}.${r("currency")}`,
      `'users', ${row}.${r("user")}::text`,
      `${row}.${r("user")}`,
    );

  const cashAccount = (row: string): string =>
    account(
      `${row}.${r("tenant")}`,
      "'expense_cash'",
      `'expenses:cash:' || ${row}.${r("currency")}`,
      `'Expenses paid ' || ${row}.${r("currency")}`,
      `${row}.${r("currency")}`,
      "null, null",
      "null",
    );

  const categoryAccount = (row: string, category: string): string =>
    account(
      `${row}.${r("tenant")}`,
      "'expense'",
      `'expenses:category:' || ${categoryKey(category)} || ':' || ${row}.${r("currency")}`,
      `'Expenses: ' || ${category}.${k("name")}`,
      `${row}.${r("currency")}`,
      "null, null",
      "null",
    );

  const reportMissing = fail(
    "EXPENSE_REPORT_NOT_FOUND",
    "no such expense report",
    "P0002",
  );

  const lineMissing = fail(
    "EXPENSE_LINE_NOT_FOUND",
    "no such expense line",
    "P0002",
  );

  const getReport = (id: string, lock = false): string => `
  ${loadRecordUnguarded(`select * into v_row from ${reports} x where x.${r("id")} = ${id}${lock ? " for update" : ""};`, reportMissing, "parent record")}${loadApproval}`;

  // A caller who can't read the report, as its select policy decides, gets
  // `missing`.
  const hidden = (missing: string): string => `
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${r("tenant")}`,
    read: {
      test: (tenant) =>
        `(coalesce(v_row.${r("user")} = auth.uid(), false) or ${ctx.can("tenant", tenant, read)})`,
    },
    missing,
    forbidden: "",
    service: SERVICE_CALLER,
  })}`;

  const ownerOnly = (missing = reportMissing): string => `${hidden(missing)}
  if not (coalesce(v_row.${r("user")} = auth.uid(), false) and ${ctx.can("tenant", `v_row.${r("tenant")}`, submit)}) then
    ${forbidden("only the member who owns the report can change it")}
  end if;`;

  const editable = `
  if ${status("v_row", "v_approval")} not in ('draft', 'rejected') then
    ${conflict("EXPENSE_REPORT_LOCKED", "only a draft or rejected report can change")}
  end if;`;

  const reader = `
  if not (coalesce(v_row.${r("user")} = auth.uid(), false) or ${can(`v_row.${r("tenant")}`, read)}) then
    ${fail("EXPENSE_REPORT_NOT_FOUND", "no such expense report", "P0002")}
  end if;`;

  const categoryArg = extraFieldsArg(categoryExtras);
  const categoryArgs = `${idType}, text, text, text, bigint, bigint`;

  const categoryInsert = insertExtraColumns(
    categories,
    categoryExtras,
    "coalesce(upsert_expense_category.fields, '{}'::jsonb)",
  );

  const policySets = [
    ...(ctx.has("categories", "currency")
      ? [[k("currency"), "upsert_expense_category.currency"]]
      : []),
    ...(limits
      ? [[k("limitAmount"), "upsert_expense_category.limit_amount"]]
      : []),
    ...(thresholds
      ? [[k("receiptOver"), "upsert_expense_category.receipt_over"]]
      : []),
  ];

  const insertColumns = `${k("tenant")}${keyed ? `, ${k("key")}` : ""}, ${k("name")}${policySets.map(([column]) => `, ${column}`).join("")}${categoryInsert.columns}`;
  const insertValues = `upsert_expense_category.tenant${keyed ? ", upsert_expense_category.key" : ""}, trim(upsert_expense_category.name)${policySets.map(([, value]) => `, ${value}`).join("")}${categoryInsert.values}`;

  const categorySets = `${k("name")} = trim(upsert_expense_category.name)${policySets.map(([column, value]) => `, ${column} = ${value}`).join("")}, ${k("archivedAt")} = null, ${k("updatedAt")} = now()${updateExtraColumns(categories, categoryExtras, "upsert_expense_category.fields")}`;

  const categoryWrite = keyed
    ? `  insert into ${categories} as x (${insertColumns})
  values (${insertValues})
  on conflict (${k("tenant")}, ${k("key")}) do update set
    ${categorySets}
  returning * into v_row;`
    : `  ${whenUntouched(
        `update ${categories} x set ${categorySets}
    where x.${k("tenant")} = upsert_expense_category.tenant and x.${k("id")}::text = upsert_expense_category.key
    returning * into v_row;`,
        `insert into ${categories} (${insertColumns})
    values (${insertValues})
    returning * into v_row;`,
      )}`;

  const categoryCheck = (category: string, tenant: string): string => `
  ${loadRecordUnguarded(
    `select * into v_category from ${categories} c
    where c.${k("id")} = ${category} and c.${k("tenant")} = ${tenant} and c.${k("archivedAt")} is null;`,
    invalid(
      "EXPENSE_CATEGORY_INVALID",
      "the category is unknown, archived or not in this organization",
    ),
    "parent record",
  )}${
    ctx.has("categories", "currency")
      ? `
  if v_category.${k("currency")} is not null and v_category.${k("currency")} <> v_row.${r("currency")} then
    ${invalid("EXPENSE_CURRENCY_MISMATCH", "the category's policy is in another currency than the report")}
  end if;`
      : ""
  }`;

  return `
-- Creates or updates the category with this key and its spend policy.${keyed ? "" : "\n-- Without a key column, key is the id of the category to update, and any\n-- other key creates one."} fields:
-- the extra columns (columns your schema files add) to set.
${categoryArg.drop(fn("upsert_expense_category"), categoryArgs)}
create or replace function ${fn("upsert_expense_category")}(tenant ${idType}, key text, name text, currency text default null, limit_amount bigint default null, receipt_over bigint default null${categoryArg.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${categories}%rowtype;
begin${endedSessionCheck(ctx)}
  if not ${can("upsert_expense_category.tenant", expenseKey(ctx, "categories"))} then
    ${forbidden("not allowed to manage expense categories")}
  end if;${
    keyed
      ? `
  if upsert_expense_category.key is null or upsert_expense_category.key !~ '^[a-z][a-z0-9_]{0,62}$' then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a key is lowercase letters, digits and underscores")}
  end if;`
      : ""
  }
  if nullif(trim(upsert_expense_category.name), '') is null then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a category needs a name")}
  end if;
  if (upsert_expense_category.limit_amount is not null or upsert_expense_category.receipt_over is not null)
    and (upsert_expense_category.currency is null or upsert_expense_category.currency !~ '^[A-Z]{3}$') then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a limit or receipt threshold needs a three-letter currency code")}
  end if;
  if upsert_expense_category.limit_amount is not null and upsert_expense_category.limit_amount <= 0 then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a limit is more than zero minor units")}
  end if;
  if upsert_expense_category.receipt_over is not null and upsert_expense_category.receipt_over < 0 then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a receipt threshold is zero or more minor units")}
  end if;${unsupported("categories", "currency", "upsert_expense_category.currency", "EXPENSE_CURRENCY_UNSUPPORTED", "this expense categories table has no currency column")}${unsupported("categories", "limitAmount", "upsert_expense_category.limit_amount", "EXPENSE_LIMIT_UNSUPPORTED", "this expense categories table has no limit column")}${unsupported("categories", "receiptOver", "upsert_expense_category.receipt_over", "EXPENSE_RECEIPT_THRESHOLD_UNSUPPORTED", "this expense categories table has no receipt threshold column")}${
    attachments === undefined
      ? `
  if upsert_expense_category.receipt_over is not null then
    ${invalid("EXPENSE_CATEGORY_INVALID", "a receipt threshold needs the attachments block")}
  end if;`
      : ""
  }
${categoryWrite}
  return ${categoryJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_expense_category")}(${categoryArgs}${categoryArg.type})`)}

create or replace function ${fn("archive_expense_category")}(category_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${categories}%rowtype;
begin${endedSessionCheck(ctx)}
  select * into v_row from ${categories} c where c.${k("id")} = archive_expense_category.category_id for update;
  if not found or not ${can(`v_row.${k("tenant")}`, expenseKey(ctx, "categories"))} then
    ${fail("EXPENSE_CATEGORY_NOT_FOUND", "no such expense category you can manage", "P0002")}
  end if;
  update ${categories} c set ${k("archivedAt")} = coalesce(c.${k("archivedAt")}, now()), ${k("updatedAt")} = now()
    where c.${k("id")} = v_row.${k("id")}
    returning * into v_row;
  ${categoryRecord("expense_category.archived", "archived an expense category")}
  return ${categoryJson("v_row")};
end;
$$;
${userGrant(`${fn("archive_expense_category")}(uuid)`)}

create or replace function ${fn("restore_expense_category")}(category_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${categories}%rowtype;
begin${endedSessionCheck(ctx)}
  select * into v_row from ${categories} c where c.${k("id")} = restore_expense_category.category_id for update;
  if not found or not ${can(`v_row.${k("tenant")}`, expenseKey(ctx, "categories"))} then
    ${fail("EXPENSE_CATEGORY_NOT_FOUND", "no such expense category you can manage", "P0002")}
  end if;
  update ${categories} c set ${k("archivedAt")} = null, ${k("updatedAt")} = now()
    where c.${k("id")} = v_row.${k("id")}
    returning * into v_row;
  ${categoryRecord("expense_category.restored", "restored an expense category")}
  return ${categoryJson("v_row")};
end;
$$;
${userGrant(`${fn("restore_expense_category")}(uuid)`)}

create or replace function ${fn("list_expense_categories")}(tenant ${idType}, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin${endedSessionCheck(ctx)}
  if not (${can("list_expense_categories.tenant", read)} or ${ctx.can("tenant", "list_expense_categories.tenant", submit)}) then
    ${forbidden("not allowed to read expense categories")}
  end if;
  return (
    select coalesce(jsonb_agg(${categoryJson("c")} order by c.${k("name")}, c.${k("id")}), '[]'::jsonb)
    from ${categories} c
    where c.${k("tenant")} = list_expense_categories.tenant
      and (coalesce(list_expense_categories.include_archived, false) or c.${k("archivedAt")} is null)
  );
end;
$$;
${userGrant(`${fn("list_expense_categories")}(${idType}, boolean)`)}

-- The organization's expense categories as a keyset page, by name (ADR 1077).
-- filters is { currency (a value or a list), archived (["true"] lists the
-- archived ones), search (name), sort (name, createdAt), direction, facet,
-- count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_expense_categories")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_expense_categories.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(categoryPage)}
begin${endedSessionCheck(ctx)}
  if not (${can("page_expense_categories.tenant", read)} or ${ctx.can("tenant", "page_expense_categories.tenant", submit)}) then
    ${forbidden("not allowed to read expense categories")}
  end if;
  ${listBody(categoryPage)}
end;
$$;
${userGrant(`${fn("page_expense_categories")}(${idType}, jsonb)`)}
${
  standalone
    ? expenseStandaloneSql(ctx)
    : `${expenseReportGuardSql(ctx, {
        forbidden,
        ...(approvals === undefined
          ? {}
          : { approvals: { table: ar, col: a } }),
      })}
-- The spend policy findings of a report, empty when it may be submitted:
-- a category total over its limit, a line over its category's receipt
-- threshold without a receipt, and a line in an archived category.
create or replace function ${fn("expense_report_violations")}(report_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.v order by q.ord, q.at), '[]'::jsonb)
  from (
    ${findings
      .map(
        (finding) => `${finding}
    union all
    `,
      )
      .join(
        "",
      )}select 3${findings.length === 0 ? " as ord" : ""}, min(l.${x("createdAt")})${findings.length === 0 ? " as at" : ""}, jsonb_build_object('kind', 'archived', 'categoryId', c.${k("id")}, 'category', c.${k("name")})${findings.length === 0 ? " as v" : ""}
      from ${lines} l join ${categories} c on c.${k("id")} = l.${x("category")}
      where l.${x("report")} = expense_report_violations.report_id and c.${k("archivedAt")} is not null
      group by c.${k("id")}
  ) q;
$$;
revoke execute on function ${fn("expense_report_violations")}(uuid) from public, anon, authenticated;

-- Opens a draft report in one currency. fields: the extra columns to set.
${extra.drop(fn("create_expense_report"), `${idType}, text, text, text`)}
create or replace function ${fn("create_expense_report")}(tenant ${idType}, title text, currency text, note text default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports}%rowtype;${approvalVar}
begin${endedSessionCheck(ctx)}
  if auth.uid() is null or not ${ctx.can("tenant", "create_expense_report.tenant", submit)} then
    ${forbidden("not allowed to submit expenses here")}
  end if;
  if nullif(trim(create_expense_report.title), '') is null then
    ${invalid("EXPENSE_REPORT_INVALID", "a report needs a title")}
  end if;
  if create_expense_report.currency is null or create_expense_report.currency !~ '^[A-Z]{3}$' then
    ${invalid("EXPENSE_REPORT_INVALID", "currency must be a three-letter currency code")}
  end if;${unsupported("reports", "note", "nullif(trim(create_expense_report.note), '')", "EXPENSE_NOTE_UNSUPPORTED", "this expense reports table has no note column")}
  insert into ${reports} (${r("tenant")}, ${r("user")}, ${r("title")}, ${r("currency")}${also("reports", "note")}${insertExtraColumns(reports, extras, "coalesce(create_expense_report.fields, '{}'::jsonb)").columns})
  values (create_expense_report.tenant, auth.uid(), trim(create_expense_report.title), create_expense_report.currency${ctx.has("reports", "note") ? ",\n    nullif(trim(create_expense_report.note), '')" : ""}${insertExtraColumns(reports, extras, "coalesce(create_expense_report.fields, '{}'::jsonb)").values})
  returning * into v_row;
  ${reportRecord("expense_report.created", "created an expense report")}
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("create_expense_report")}(${idType}, text, text, text${extra.type})`)}

create or replace function ${fn("create_expense_line")}(report_id uuid, category_id uuid, spent_on date, amount bigint, description text, merchant text default null, currency text default null, dimensions jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_category ${categories}%rowtype;
  v_line ${lines}%rowtype;
begin${endedSessionCheck(ctx)}${getReport("create_expense_line.report_id", true)}${ownerOnly()}${editable}${categoryCheck("create_expense_line.category_id", `v_row.${r("tenant")}`)}
  if create_expense_line.spent_on is null then
    ${invalid("EXPENSE_LINE_INVALID", "a line needs spent_on")}
  end if;
  if create_expense_line.currency is not null and create_expense_line.currency <> v_row.${r("currency")} then
    ${invalid("EXPENSE_CURRENCY_MISMATCH", "the amount is in another currency than the report")}
  end if;
  if create_expense_line.amount is null or create_expense_line.amount <= 0 then
    ${invalid("EXPENSE_LINE_INVALID", "an amount is more than zero minor units")}
  end if;
  if nullif(trim(create_expense_line.description), '') is null then
    ${invalid("EXPENSE_LINE_INVALID", "a line needs a description")}
  end if;${unsupported("lines", "merchant", "nullif(trim(create_expense_line.merchant), '')", "EXPENSE_MERCHANT_UNSUPPORTED", "this expense lines table has no merchant column")}${dimensionsCheck("create_expense_line")}
  insert into ${lines} (${x("tenant")}, ${x("report")}, ${x("category")}, ${x("spentOn")}, ${x("description")}${also("lines", "merchant")}${also("lines", "dimensions")}, ${x("amount")})
  values (v_row.${r("tenant")}, v_row.${r("id")}, v_category.${k("id")}, create_expense_line.spent_on, trim(create_expense_line.description),
    ${ctx.has("lines", "merchant") ? "nullif(trim(create_expense_line.merchant), ''), " : ""}${ctx.has("lines", "dimensions") ? "coalesce(nullif(create_expense_line.dimensions, 'null'::jsonb), '{}'::jsonb), " : ""}create_expense_line.amount)
  returning * into v_line;
  update ${reports} x set ${r("updatedAt")} = now() where x.${r("id")} = v_row.${r("id")};
  return ${lineJson("v_line")};
end;
$$;
${userGrant(`${fn("create_expense_line")}(uuid, uuid, date, bigint, text, text, text, jsonb)`)}

-- Changes a line of a draft or rejected report; null keeps a value.
create or replace function ${fn("update_expense_line")}(line_id uuid, category_id uuid default null, spent_on date default null, amount bigint default null, description text default null, merchant text default null, currency text default null, dimensions jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_category ${categories}%rowtype;
  v_line ${lines}%rowtype;
begin${endedSessionCheck(ctx)}
  ${loadRecordUnguarded(`select * into v_line from ${lines} l where l.${x("id")} = update_expense_line.line_id;`, lineMissing, "guard in function")}${getReport(`v_line.${x("report")}`, true)}${ownerOnly(lineMissing)}${editable}
  if update_expense_line.category_id is not null then${categoryCheck("update_expense_line.category_id", `v_row.${r("tenant")}`)}
  end if;
  if update_expense_line.currency is not null and update_expense_line.currency <> v_row.${r("currency")} then
    ${invalid("EXPENSE_CURRENCY_MISMATCH", "the amount is in another currency than the report")}
  end if;
  if update_expense_line.amount is not null and update_expense_line.amount <= 0 then
    ${invalid("EXPENSE_LINE_INVALID", "an amount is more than zero minor units")}
  end if;${unsupported("lines", "merchant", "nullif(trim(update_expense_line.merchant), '')", "EXPENSE_MERCHANT_UNSUPPORTED", "this expense lines table has no merchant column")}${dimensionsCheck("update_expense_line")}
  update ${lines} l set
      ${x("category")} = coalesce(update_expense_line.category_id, l.${x("category")}),
      ${x("spentOn")} = coalesce(update_expense_line.spent_on, l.${x("spentOn")}),
      ${x("amount")} = coalesce(update_expense_line.amount, l.${x("amount")}),
      ${x("description")} = coalesce(nullif(trim(update_expense_line.description), ''), l.${x("description")}),${ctx.has("lines", "merchant") ? `\n      ${x("merchant")} = coalesce(nullif(trim(update_expense_line.merchant), ''), l.${x("merchant")}),` : ""}${ctx.has("lines", "dimensions") ? `\n      ${x("dimensions")} = coalesce(nullif(update_expense_line.dimensions, 'null'::jsonb), l.${x("dimensions")}),` : ""}
      ${x("updatedAt")} = now()
    where l.${x("id")} = v_line.${x("id")}
    returning * into v_line;
  update ${reports} x set ${r("updatedAt")} = now() where x.${r("id")} = v_row.${r("id")};
  return ${lineJson("v_line")};
end;
$$;
${userGrant(`${fn("update_expense_line")}(uuid, uuid, date, bigint, text, text, text, jsonb)`)}

create or replace function ${fn("delete_expense_line")}(line_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_line ${lines}%rowtype;
begin${endedSessionCheck(ctx)}
  ${loadRecordUnguarded(`select * into v_line from ${lines} l where l.${x("id")} = delete_expense_line.line_id;`, lineMissing, "guard in function")}${getReport(`v_line.${x("report")}`, true)}${ownerOnly(lineMissing)}${editable}
  delete from ${lines} l where l.${x("id")} = v_line.${x("id")};
  update ${reports} x set ${r("updatedAt")} = now() where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("delete_expense_line")}(uuid)`)}

create or replace function ${fn("check_expense_report")}(report_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
begin${endedSessionCheck(ctx)}${getReport("check_expense_report.report_id")}${reader}
  return ${fn("expense_report_violations")}(v_row.${r("id")});
end;
$$;
${userGrant(`${fn("check_expense_report")}(uuid)`)}

-- Submits a draft or rejected report for approval. Fails with
-- EXPENSE_POLICY_VIOLATION, listing the findings, while the report breaks
-- the spend policy.
create or replace function ${fn("submit_expense_report")}(report_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_violations jsonb;${approvals === undefined ? "" : "\n  v_request jsonb;\n  v_payload jsonb;\n  v_policy jsonb;"}
begin${endedSessionCheck(ctx)}${getReport("submit_expense_report.report_id", true)}${ownerOnly()}${editable}
  if not exists (select 1 from ${lines} l where l.${x("report")} = v_row.${r("id")}) then
    ${invalid("EXPENSE_REPORT_EMPTY", "a report needs at least one line")}
  end if;
  v_violations := ${fn("expense_report_violations")}(v_row.${r("id")});
  if jsonb_array_length(v_violations) > 0 then
    ${raise("the report breaks the spend policy: %", "22023", "EXPENSE_POLICY_VIOLATION", "v_violations::text")}
  end if;${
    approvals === undefined
      ? `
  update ${reports} x set ${r("submittedAt")} = now()${alsoSet("reports", "rejectedAt", "null")}${alsoSet("reports", "decidedBy", "null")}${alsoSet("reports", "decisionNote", "null")}, ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;`
      : `
  v_payload := jsonb_build_object('userId', v_row.${r("user")}, 'title', v_row.${r("title")}, 'total', ${total("v_row")}::text, 'currency', v_row.${r("currency")});
  v_policy := ${approvals.fn("approval_block_policy")}(v_row.${r("tenant")}, ${sqlString(EXPENSE_REPORT_SUBJECT)}, 'approve', v_payload, ${sqlString(policy)}::jsonb, true);
  v_request := ${approvals.fn("open_approval")}(
    v_row.${r("tenant")}, ${sqlString(EXPENSE_REPORT_SUBJECT)}, v_row.${r("id")}::text, 'approve',
    v_policy, ${or("reports", "v_row", "note")}, v_payload
  );
  update ${reports} x set ${r("approval")} = (v_request ->> 'id')::uuid, ${r("submittedAt")} = now(), ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;${loadApproval}`
  }
  ${reportRecord("expense_report.submitted", "submitted an expense report", `, 'approvalId', ${or("reports", "v_row", "approval")}`)}
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("submit_expense_report")}(uuid)`)}

-- Books an approved report once its approval is final: each category's
-- total on its expense account, the sum owed to the member on their payable
-- account. Approvals calls it; it isn't granted to anyone.
create or replace function ${fn("approve_expense_report")}(report_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_lines jsonb;
  v_tx uuid;
begin
  ${loadRecordUnguarded(
    `select * into v_row from ${reports} x
    where x.${r("id")} = approve_expense_report.report_id and x.${r("approvedAt")} is null and x.${r("cancelledAt")} is null
    for update;`,
    "return;",
    "internal function",
  )}
  select jsonb_agg(jsonb_build_object('account', ${categoryAccount("v_row", "c")}, 'amount', q.total) order by ${categoryKey("c")})
    into v_lines
  from (
    select l.${x("category")} as category, sum(l.${x("amount")}) as total
    from ${lines} l where l.${x("report")} = v_row.${r("id")} group by l.${x("category")}
  ) q join ${categories} c on c.${k("id")} = q.category;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('account', ${payableAccount("v_row")}, 'amount', -${total("v_row")}));
  v_tx := ${ledger?.fn("ledger_post") ?? ""}(v_row.${r("tenant")}, 'expense.approved', v_lines,
    'expenses', v_row.${r("id")}::text, left('Expenses: ' || v_row.${r("title")}, 500), 'expense:' || v_row.${r("id")}::text || ':approved', null,
    jsonb_build_object('reportId', v_row.${r("id")}, 'userId', v_row.${r("user")}),
    memo_key => 'expense.approved', memo_params => jsonb_build_object('title', v_row.${r("title")}));
  update ${reports} x set ${r("approvedAt")} = now()${alsoSet("reports", "approvalTransaction", "v_tx")}, ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;${loadApproval}
  ${bookSource(ctx, "expense_report", `v_row.${r("id")}`)}
  ${reportRecord("expense_report.approved", "approved an expense report", ", 'transactionId', v_tx", "billing")}
end;
$$;
revoke execute on function ${fn("approve_expense_report")}(uuid) from public, anon, authenticated;

-- Pays an approved report back: the member's payable account is settled
-- from expense cash.
-- @bsb-human-only
create or replace function ${fn("reimburse_expense_report")}(report_id uuid, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
  v_tx uuid;
begin${endedSessionCheck(ctx)}${getReport("reimburse_expense_report.report_id", true)}${hidden(reportMissing)}
  if not ${can(`v_row.${r("tenant")}`, expenseKey(ctx, "reimburse"))} then
    ${forbidden("not allowed to reimburse expenses")}
  end if;
  if ${status("v_row", "v_approval")} <> 'approved' then
    ${conflict("EXPENSE_REPORT_LOCKED", "only an approved report can be reimbursed")}
  end if;
  v_tx := ${ledger?.fn("ledger_post") ?? ""}(v_row.${r("tenant")}, 'expense.reimbursed',
    jsonb_build_array(
      jsonb_build_object('account', ${payableAccount("v_row")}, 'amount', ${total("v_row")}),
      jsonb_build_object('account', ${cashAccount("v_row")}, 'amount', -${total("v_row")})),
    'expenses', v_row.${r("id")}::text, left('Reimbursed: ' || v_row.${r("title")}, 500), 'expense:' || v_row.${r("id")}::text || ':reimbursed',
    reimburse_expense_report.paid_at,
    jsonb_strip_nulls(jsonb_build_object('reportId', v_row.${r("id")}, 'reference', nullif(trim(reimburse_expense_report.reference), ''))),
    memo_key => 'expense.reimbursed', memo_params => jsonb_build_object('title', v_row.${r("title")}));
  update ${reports} x set ${r("reimbursedAt")} = coalesce(reimburse_expense_report.paid_at, now())${alsoSet("reports", "reimbursement", "v_tx")}, ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  ${bookSource(ctx, "expense_reimbursement", `v_row.${r("id")}`)}
  ${reportRecord("expense_report.reimbursed", "reimbursed an expense report", ", 'transactionId', v_tx", "billing")}
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("reimburse_expense_report")}(uuid, timestamptz, text)`)}

-- Withdraws a report that isn't approved yet: its owner or a manager. A
-- pending approval is cancelled with it.
create or replace function ${fn("cancel_expense_report")}(report_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
begin${endedSessionCheck(ctx)}${getReport("cancel_expense_report.report_id", true)}${hidden(reportMissing)}
  if not (coalesce(v_row.${r("user")} = auth.uid(), false) or ${can(`v_row.${r("tenant")}`, manage)}) then
    ${forbidden("not allowed to cancel this expense report")}
  end if;
  if ${status("v_row", "v_approval")} not in ('draft', 'submitted', 'rejected') then
    ${conflict("EXPENSE_REPORT_LOCKED", "an approved, reimbursed or cancelled report can't be cancelled")}
  end if;
${
  approvals === undefined
    ? ""
    : `  update ${ar} p set ${a("status")} = 'cancelled', ${a("decidedAt")} = now()
    where p.${a("id")} = v_row.${r("approval")} and p.${a("status")} = 'pending';
`
}  update ${reports} x set ${r("cancelledAt")} = now(), ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;${loadApproval}
  ${reportRecord("expense_report.cancelled", "cancelled an expense report")}
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("cancel_expense_report")}(uuid)`)}
${approvals === undefined ? decide() : ""}
create or replace function ${fn("get_expense_report")}(report_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${reports}%rowtype;${approvalVar}
begin${endedSessionCheck(ctx)}${getReport("get_expense_report.report_id")}${reader}
  return ${reportJson("v_row", "v_approval")};
end;
$$;
${userGrant(`${fn("get_expense_report")}(uuid)`)}

-- Reports, newest first: the caller's, or everyone's (or one member's) with
-- expenses.read.
create or replace function ${fn("list_expense_reports")}(tenant ${idType}, user_id uuid default null, status text default null, everyone boolean default false, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_reader boolean := ${can("list_expense_reports.tenant", read)};
begin${endedSessionCheck(ctx)}
  if not (v_reader or ${ctx.can("tenant", "list_expense_reports.tenant", submit)}) then
    ${forbidden("not allowed to list expense reports")}
  end if;
  if not v_reader and (coalesce(list_expense_reports.everyone, false) or (list_expense_reports.user_id is not null and list_expense_reports.user_id is distinct from auth.uid())) then
    ${forbidden("not allowed to read another member's expenses")}
  end if;
  return (
    select coalesce(jsonb_agg(z.item order by z.created desc, z.id), '[]'::jsonb)
    from (
      select ${reportJson("q", "p")} as item, q.${r("createdAt")} as created, q.${r("id")} as id
      from ${reports} q${approvals === undefined ? "" : `\n      left join ${ar} p on p.${a("id")} = q.${r("approval")}`}
      where q.${r("tenant")} = list_expense_reports.tenant
        and (case
          when coalesce(list_expense_reports.everyone, false) then true
          when list_expense_reports.user_id is not null then q.${r("user")} = list_expense_reports.user_id
          else q.${r("user")} = auth.uid()
        end)
        and (list_expense_reports.status is null or ${status("q", "p")} = list_expense_reports.status)
      order by q.${r("createdAt")} desc, q.${r("id")}
      limit ${pageSize("list_expense_reports.page_size", 100, 500)}
    ) z
  );
end;
$$;
${userGrant(`${fn("list_expense_reports")}(${idType}, uuid, text, boolean, integer)`)}

-- Reports as a keyset page, newest first: the caller's, or everyone's with
-- expenses.read unless filters.mine is true (ADR 1077). filters is { userId,
-- status, currency (each a value or a list), mine (["true"]), search (title),
-- sort (createdAt, title), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function ${fn("page_expense_reports")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_expense_reports.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  v_reader boolean := ${can("page_expense_reports.tenant", read)};
  ${listDeclare(reportPage)}
begin${endedSessionCheck(ctx)}
  if not (v_reader or ${ctx.can("tenant", "page_expense_reports.tenant", submit)}) then
    ${forbidden("not allowed to list expense reports")}
  end if;
  ${listBody(reportPage)}
end;
$$;
${userGrant(`${fn("page_expense_reports")}(${idType}, jsonb)`)}
`
}`;
}
