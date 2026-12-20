import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { sqlFunction } from "../builders.ts";
import { employeeKeySql } from "../employee-key-sql.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  recordGuard,
  requireTouched,
} from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  insertExtraColumns,
  schemaPreamble,
  SERVICE_CALLER,
  updateExtraColumns,
  conflict,
} from "../shared.ts";
import { managerMatch } from "./approvals-tenant.ts";
import { appFunction } from "./direct-approver.ts";
import { leaveBalanceFunctions, unpostTaken } from "./leave-balances.ts";
import { leaveCalendar } from "./leave-calendar.ts";
import {
  LEAVE_CONTRIBUTES,
  RESERVED,
  leaveApprovalSubject,
  leaveContract,
  leavePolicy,
  leaveApprovalOwner,
  leaveStatusMode,
  workingDaysOf,
} from "./leave-contract.ts";
import { leaveDecisionFunctionsSql } from "./leave-decisions.ts";
import {
  leaveEndPart,
  leaveFeed,
  leavePartial,
  leaveStartPart,
  leaveTypeKey,
} from "./leave-feed.ts";
import { leaveLedgerFunctions } from "./leave-ledger.ts";
import { LEAVE_NAMES } from "./leave-names.ts";
import {
  dropSignatures,
  halfDays,
  leaveAutoApprove,
  leaveBalancesTable,
  leaveConfidentialFilter,
  leaveConfidentialReader,
  leaveOwner,
  leaveParts,
} from "./leave-owner.ts";
import {
  INTEGRATES,
  INTERNAL,
  leaveSeeds,
  leaveDependencies,
  periodFunctions,
} from "./leave-periods.ts";
import { leaveQueryFunctionsSql } from "./leave-queries.ts";
import { leaveTablesSql } from "./leave-tables.ts";
import { typeArchiveFunctions } from "./leave-type-archive.ts";
import { moduleOperations } from "./permissions-model.ts";

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  // options.approvals: false keeps the decision on the request: the app or
  // a member with the approve permission decides it with decide_leave_request.
  const statusMode = leaveStatusMode(ctx);
  const approvals = statusMode ? undefined : ctx.of("approvals");
  // A mapped rejected_at closes a request in both modes, so a rejection from
  // before an app switched to approvals mode stays closed without an approval.
  const rejections = ctx.has("requests", "rejectedAt");

  if (approvals?.mode === "custom") {
    throw new TypeError(
      "blocks.leave needs the approvals tables; approvals can't be in custom mode",
    );
  }

  const owner = leaveOwner(ctx);
  const parts = leaveParts(ctx);
  const appBalances = leaveBalancesTable(ctx);
  const me = owner.variable;
  const types = ctx.table("types");
  const requests = ctx.table("requests");
  const ty = (column: string): string => ctx.col("types", column);
  const q = (column: string): string => ctx.col("requests", column);
  const ar = approvals?.table("requests") ?? "";

  const a = (column: string): string =>
    approvals?.col("requests", column) ?? "";

  // Joins a request alias to its approval request as `approval`.
  const joinApproval = (alias: string, approval: string): string =>
    approvals === undefined
      ? ""
      : `\n    left join ${ar} ${approval} on ${approval}.${a("id")} = ${alias}.${q("approval")}`;

  const approvalVar =
    approvals === undefined ? "" : `\n  v_approval ${ar}%rowtype;`;

  const loadApproval =
    approvals === undefined
      ? ""
      : `\n  select * into v_approval from ${ar} x where x.${a("id")} = v_row.${q("approval")};`;

  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("leave");
  const request = ctx.permission("request", permissions.request);
  const read = ctx.permission("read", permissions.read);
  const manage = ctx.permission("manage", permissions.manage);
  const policy = leavePolicy(ctx);
  const working = `array[${workingDaysOf(ctx).join(", ")}]`;
  const allowNegative = ctx.flag("allowNegative", false);
  const idType = ctx.idType;
  const extras = ctx.extraColumns("requests", RESERVED);
  const extra = extraFieldsArg(extras);
  const auto = leaveAutoApprove(ctx);

  const inserted = insertExtraColumns(
    requests,
    extras,
    "coalesce(request_leave.fields, '{}'::jsonb)",
  );

  const forbidden = (message: string): string =>
    fail("LEAVE_FORBIDDEN", message);

  const invalid = (message: string): string =>
    fail("LEAVE_INVALID", message, "22023");

  // Without approvals, the block's own requests table has no approval column.
  const missing = approvals === undefined ? "requests.approval" : "";

  const has = (table: string, logical: string): boolean =>
    ctx.has(table, logical) && `${table}.${logical}` !== missing;

  // A column of row, or null when the app maps it to null.
  const or = (table: string, row: string, logical: string): string =>
    has(table, logical) ? `${row}.${ctx.col(table, logical)}` : "null";

  // ", <column>" for an insert's column list, when the column exists.
  const also = (table: string, logical: string): string =>
    has(table, logical) ? `, ${ctx.col(table, logical)}` : "";

  // ", <value>" matching also().
  const alsoValue = (table: string, logical: string, value: string): string =>
    has(table, logical) ? `, ${value}` : "";

  // A column definition, left out when the app maps the column to null.
  const column = (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has(table, logical)
      ? `\n  ${definition(ctx.col(table, logical))},`
      : "";

  // Refuses a non-null argument the types table has no column for.
  const typeUnsupported = (
    logical: string,
    arg: string,
    thing: string,
  ): string =>
    ctx.has("types", logical)
      ? ""
      : `
  if ${arg} is not null then
    ${fail(`LEAVE_${thing.toUpperCase().replaceAll(" ", "_")}_UNSUPPORTED`, `this leave types table has no ${thing} column`, "22023")}
  end if;`;

  // The type's columns upsert_leave_type writes, with their arguments.
  const typeSettings = (
    [
      ["allowance", "upsert_leave_type.allowance"],
      ["carryoverMax", "upsert_leave_type.carryover_max"],
      ["color", "upsert_leave_type.color"],
      ["autoApprove", "coalesce(upsert_leave_type.auto_approve, false)"],
    ] as const
  ).filter(([logical]) =>
    logical === "autoApprove" ? auto : ctx.has("types", logical),
  );

  // The upsert's third line of the type's settings, after allowance.
  const settingsLine = typeSettings
    .filter(([logical]) => logical !== "allowance")
    .map(([logical]) => `${ty(logical)} = excluded.${ty(logical)}`)
    .join(", ");

  const unitArg = ctx.cast(
    "types",
    "unit",
    "coalesce(upsert_leave_type.unit, 'days')",
  );

  // upsert_leave_type's write: an upsert by key, or by id without a key column.
  const typeUpsert = ctx.has("types", "key")
    ? `  insert into ${types} (${ty("tenant")}, ${ty("key")}, ${ty("name")}, ${ty("unit")}, ${ty("paid")}, ${ty("tracked")}${typeSettings.map(([logical]) => `, ${ty(logical)}`).join("")})
  values (upsert_leave_type.tenant, upsert_leave_type.key, upsert_leave_type.name, ${unitArg}, coalesce(upsert_leave_type.paid, true), coalesce(upsert_leave_type.tracked, true)${typeSettings.map(([, arg]) => `, ${arg}`).join("")})
  on conflict (${ty("tenant")}, ${ty("key")}) do update
    set ${ty("name")} = excluded.${ty("name")}, ${ty("unit")} = excluded.${ty("unit")}, ${ty("paid")} = excluded.${ty("paid")},
      ${ty("tracked")} = excluded.${ty("tracked")}${ctx.has("types", "allowance") ? `, ${ty("allowance")} = excluded.${ty("allowance")}` : ""},
      ${settingsLine === "" ? "" : `${settingsLine},\n      `}${ty("archivedAt")} = null, ${ty("updatedAt")} = now()
  returning * into v_row;`
    : `  select * into v_row from ${types} x
    where x.${ty("tenant")} = upsert_leave_type.tenant and x.${ty("id")} = better_supabase.try_column_type(upsert_leave_type.key, (null::${types}).${ty("id")})
    for update;
  if found then
    update ${types} x
      set ${ty("name")} = upsert_leave_type.name, ${ty("unit")} = ${unitArg}, ${ty("paid")} = coalesce(upsert_leave_type.paid, true),
        ${ty("tracked")} = coalesce(upsert_leave_type.tracked, true)${typeSettings.map(([logical, arg]) => `, ${ty(logical)} = ${arg}`).join("")}, ${ty("archivedAt")} = null, ${ty("updatedAt")} = now()
      where x.${ty("id")} = v_row.${ty("id")}
      returning * into v_row;
  else
    insert into ${types} (${ty("tenant")}, ${ty("name")}, ${ty("unit")}, ${ty("paid")}, ${ty("tracked")}${typeSettings.map(([logical]) => `, ${ty(logical)}`).join("")})
    values (upsert_leave_type.tenant, upsert_leave_type.name, ${unitArg}, coalesce(upsert_leave_type.paid, true), coalesce(upsert_leave_type.tracked, true)${typeSettings.map(([, arg]) => `, ${arg}`).join("")})
    returning * into v_row;
  end if;`;

  const status = (row: string, approval: string): string =>
    approvals === undefined
      ? `case when ${row}.${q("cancelledAt")} is not null then 'cancelled' when ${row}.${q("approvedAt")} is not null then 'approved'${rejections ? ` when ${row}.${q("rejectedAt")} is not null then 'rejected'` : ""} else 'pending' end`
      : `case when ${row}.${q("cancelledAt")} is not null then 'cancelled' when ${row}.${q("approvedAt")} is not null then 'approved'${rejections ? ` when ${row}.${q("rejectedAt")} is not null then 'rejected'` : ""} when ${approval}.${a("status")} in ('rejected', 'expired') then 'rejected' when ${approval}.${a("status")} = 'cancelled' then 'cancelled' else 'pending' end`;

  const typeJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${ty("id")}, 'organizationId', ${row}.${ty("tenant")}, 'key', ${leaveTypeKey(ctx, row)}, 'name', ${row}.${ty("name")}, 'unit', ${row}.${ty("unit")}, 'paid', ${row}.${ty("paid")}, 'tracked', ${row}.${ty("tracked")}, 'allowance', ${or("types", row, "allowance")}::text, 'carryoverMax', ${or("types", row, "carryoverMax")}::text, 'color', ${or("types", row, "color")}${auto ? `, 'autoApprove', ${row}.${ty("autoApprove")}` : ""}, 'archivedAt', ${row}.${ty("archivedAt")}, 'createdAt', ${row}.${ty("createdAt")}, 'updatedAt', ${row}.${ty("updatedAt")})`;

  const approve = ctx.permission("approve", permissions.approve);

  const mineRow = (row: string): string =>
    owner.employee
      ? `${fn("leave_is_mine")}(${row}.${q("tenant")}, ${row}.${q("employee")})`
      : `${row}.${q("user")} = auth.uid()`;

  const requestNotFound = fail(
    "LEAVE_REQUEST_NOT_FOUND",
    "leave request not found",
    "P0002",
  );

  // Runs requestNotFound unless the caller sees request `row` as
  // leave_requests_read decides: their own (or their report's) request, or the
  // read permission, which a confidential type narrows to its key holders.
  const hideRequest = (row: string): string =>
    recordGuard({
      scope: ctx.scope,
      tenant: `${row}.${q("tenant")}`,
      read: {
        test: (tenant) =>
          `(coalesce(${mineRow(row)}, false) or (${ctx.can("tenant", tenant, read)}${leaveConfidentialFilter(ctx, `${row}.${q("type")}`, leaveConfidentialReader(ctx, tenant))}))`,
      },
      missing: requestNotFound,
      forbidden: requestNotFound,
      service: SERVICE_CALLER,
    });

  // A request's note is the requester's, their manager's and the deciders'
  // to read; another member with the read permission gets null.
  const noteReader = (row: string): string => {
    const tenant = `${row}.${q("tenant")}`;

    const manager = owner.employee
      ? "false"
      : managerMatch(ctx, {
          requester: `${row}.${q("user")}`,
          tenant,
          user: "auth.uid()",
        });

    return `(${SERVICE_CALLER} or coalesce(${mineRow(row)}, false)${manager === "false" ? "" : ` or ${manager}`} or ${ctx.can("tenant", tenant, approve)} or ${ctx.can("tenant", tenant, manage)})`;
  };

  const noteJson = (row: string): string =>
    ctx.has("requests", "note")
      ? `case when ${noteReader(row)} then ${row}.${q("note")} end`
      : "null";

  const requestJson = (
    row: string,
    approval: string,
    statusSql = status(row, approval),
  ): string =>
    `jsonb_build_object('id', ${row}.${q("id")}, 'organizationId', ${row}.${q("tenant")}, 'userId', ${or("requests", row, "user")}${owner.json(row)}, 'typeId', ${row}.${q("type")}, 'startsOn', ${row}.${q("startsOn")}, 'endsOn', ${row}.${q("endsOn")}, 'partial', ${leavePartial(ctx, row)}${parts ? `, 'startPart', ${leaveStartPart(ctx, row)}, 'endPart', ${leaveEndPart(ctx, row)}` : ""}, 'amount', ${row}.${q("amount")}::text, 'note', ${noteJson(row)}, 'status', ${statusSql}, 'approvalId', ${or("requests", row, "approval")}, 'approvedAt', ${row}.${q("approvedAt")}, 'cancelledAt', ${row}.${q("cancelledAt")}, 'createdAt', ${row}.${q("createdAt")}, 'updatedAt', ${row}.${q("updatedAt")}${extraFieldsJson(row, extras)})`;

  const requestRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${q("tenant")}, 'id', ${row}.${q("id")}, 'userId', ${or("requests", row, "user")}${owner.json(row)}, 'typeId', ${row}.${q("type")}, 'startsOn', ${row}.${q("startsOn")}, 'endsOn', ${row}.${q("endsOn")}, 'amount', ${row}.${q("amount")}::text, 'approvalId', ${or("requests", row, "approval")})`,
      subject: `'leave-requests/' || ${row}.${q("id")}::text`,
      tenant: `${row}.${q("tenant")}`,
      audit: {
        category: "data",
        targetType: "leave_request",
        recordId: `${row}.${q("id")}::text`,
        summary: `${sqlString(summary)} || ' from ' || ${row}.${q("startsOn")}::text || ' to ' || ${row}.${q("endsOn")}::text`,
      },
    });

  const period = (row: string): string =>
    `extract(year from ${row}.${q("startsOn")})::integer`;

  const pendingIn = (alias: string, approval: string): string =>
    approvals === undefined
      ? `${alias}.${q("cancelledAt")} is null and ${alias}.${q("approvedAt")} is null${rejections ? ` and ${alias}.${q("rejectedAt")} is null` : ""}`
      : `${alias}.${q("cancelledAt")} is null and ${alias}.${q("approvedAt")} is null and ${approval}.${a("status")} = 'pending'`;

  const approvalRow = approvals === undefined ? "" : "v_approval";

  const decision = (column: string, value: string): string =>
    ctx.has("requests", column) ? `, ${q(column)} = ${value}` : "";

  // The decision columns, in both modes: approvals mode stamps them from the
  // approval's final decision (leave_approval_decided).
  const decisionColumns: readonly (readonly [
    string,
    (name: string) => string,
  ])[] = [
    ["rejectedAt", (name) => `${name} timestamptz`],
    ["decidedBy", (name) => `${name} uuid`],
    [
      "decisionNote",
      (name) =>
        `${name} text check (${name} is null or length(${name}) <= 2000)`,
    ],
  ];

  const { decidedFunction, selfDecides, decide } = leaveDecisionFunctionsSql({
    ctx,
    owner,
    approvals,
    statusMode,
    rejections,
    requests,
    q,
    fn,
    approve,
    decision,
    pendingIn,
    requestRecord,
    requestJson,
    forbidden,
    invalid,
  });

  const balanceCheck = allowNegative
    ? ""
    : `
  if v_type.${ty("tracked")} and ${fn("leave_available")}(request_leave.tenant, ${me}, v_type.${ty("id")}, ${appBalances ? "request_leave.starts_on" : "extract(year from request_leave.starts_on)::integer"}) < v_amount then
    ${fail("LEAVE_BALANCE_EXCEEDED", "this request is more than the available balance", "23514")}
  end if;`;

  const tables = leaveTablesSql({
    ctx,
    owner,
    approvals,
    types,
    requests,
    ty,
    q,
    ar,
    a,
    auto,
    request,
    read,
    decisionColumns,
    column,
  });

  const pending = (
    tenant: string,
    user: string,
    type: string,
    year: string,
  ): string =>
    `coalesce((select sum(r.${q("amount")}) from ${requests} r${joinApproval("r", "p").replace("\n    ", "\n      ")}
      where r.${q("tenant")} = ${tenant} and r.${owner.column} = ${user}
        and r.${q("type")} = ${type} and ${period("r")} = ${year}
        and ${pendingIn("r", "p")}), 0)`;

  const requestBase = `${idType}, uuid, date, date, text, numeric, text`;
  const listBase = `${idType}, uuid, text, date, date, boolean, integer`;
  const requestTypes = `${requestBase}${parts ? ", text, text" : ""}${owner.employee ? ", uuid" : ""}`;
  const requestParams = `${parts ? ", start_part text default null, end_part text default null" : ""}${owner.employee ? ", employee_id uuid default null" : ""}`;

  const ownerColumns = owner.employee
    ? `${ctx.has("requests", "user") ? `${q("user")}, ` : ""}${q("employee")}`
    : q("user");

  const ownerValues = owner.employee
    ? `${ctx.has("requests", "user") ? "v_user, " : ""}v_owner`
    : "v_me";

  const existing = halfDays(
    `r.${q("startsOn")}`,
    `r.${q("endsOn")}`,
    leaveStartPart(ctx, "r"),
    leaveEndPart(ctx, "r"),
  );

  const employeeKey =
    ctx.installed("employees") && !owner.employee
      ? employeeKeySql(ctx.of("employees"), { owner: ctx, table: "requests" })
      : "";

  // Sets v_partial, v_start, v_end and v_amount for v_type from the dates,
  // the hours and the parts of the day, with v_partial set beforehand.
  const measure = (a: {
    readonly starts: string;
    readonly ends: string;
    readonly hours: string;
    readonly startPart: string;
    readonly endPart: string;
  }): string =>
    parts
      ? `  if v_partial not in ('full', 'morning', 'afternoon', 'hours') then
    ${invalid("partial must be full, morning, afternoon or hours")}
  end if;
  v_start := coalesce(${a.startPart}, case v_partial when 'afternoon' then 'afternoon' when 'hours' then 'hours' else 'full' end);
  v_end := coalesce(${a.endPart}, case v_partial when 'morning' then 'morning' when 'hours' then 'hours' else 'full' end);
  if v_start not in ('full', 'morning', 'afternoon', 'hours') or v_end not in ('full', 'morning', 'afternoon', 'hours') then
    ${invalid("start_part and end_part must be full, morning, afternoon or hours")}
  end if;
  if (v_start = 'hours' or v_end = 'hours') and (v_start <> v_end or ${a.starts} <> ${a.ends}) then
    ${invalid("a request in hours starts and ends in hours on the same date")}
  end if;
  if ${a.starts} = ${a.ends} and v_start = 'afternoon' and v_end = 'morning' then
    ${invalid("a single day can't start in the afternoon and end in the morning")}
  end if;
  if v_type.${ty("unit")} = 'hours' then
    if ${a.hours} is null or ${a.hours} <= 0 then
      ${invalid("an hours type needs hours greater than zero")}
    end if;
    v_amount := ${a.hours};
  else
    if v_start = 'hours' then
      ${invalid("a day type takes parts full, morning or afternoon")}
    end if;
    v_amount := ${fn("leave_working_days")}(${a.starts}, ${a.ends})
      - case when v_start = 'afternoon' and ${fn("leave_working_days")}(${a.starts}, ${a.starts}) = 1 then 0.5 else 0 end
      - case when v_end = 'morning' and ${fn("leave_working_days")}(${a.ends}, ${a.ends}) = 1 then 0.5 else 0 end;
  end if;
  v_partial := case when v_start = 'hours' then 'hours'
    when ${a.starts} = ${a.ends} and v_start = 'afternoon' then 'afternoon'
    when ${a.starts} = ${a.ends} and v_end = 'morning' then 'morning'
    else 'full' end;`
      : `  if v_partial not in ('full', 'morning', 'afternoon', 'hours') then
    ${invalid("partial must be full, morning, afternoon or hours")}
  end if;
  if v_type.${ty("unit")} = 'hours' then
    if v_partial <> 'hours' and v_partial <> 'full' then
      ${invalid("an hours type takes partial hours")}
    end if;
    if ${a.hours} is null or ${a.hours} <= 0 then
      ${invalid("an hours type needs hours greater than zero")}
    end if;
    v_partial := 'hours';
    v_amount := ${a.hours};
  else
    if v_partial = 'hours' then
      ${invalid("a day type takes partial full, morning or afternoon")}
    end if;
    if v_partial in ('morning', 'afternoon') and ${a.starts} <> ${a.ends} then
      ${invalid("a half day starts and ends on the same date")}
    end if;${
      ctx.has("requests", "partial")
        ? ""
        : `
    if v_partial <> 'full' then
      ${fail("LEAVE_PARTIAL_UNSUPPORTED", "this leave requests table has no partial column, so a request takes whole days", "22023")}
    end if;`
    }
    v_amount := ${fn("leave_working_days")}(${a.starts}, ${a.ends})
      * case when v_partial = 'full' then 1 else 0.5 end;
  end if;`;

  // Refuses leave of the owner in v_owner or v_me that overlaps these dates,
  // other than request self.
  const overlapCheck = (
    tenant: string,
    starts: string,
    ends: string,
    self?: string,
  ): string => `  if exists (
    select 1 from ${requests} r${joinApproval("r", "p")}
    where r.${q("tenant")} = ${tenant} and r.${owner.column} = ${me}
      and r.${q("cancelledAt")} is null${self === undefined ? "" : ` and r.${q("id")} <> ${self}`} and (r.${q("approvedAt")} is not null or ${approvals === undefined ? `(${pendingIn("r", "p")})` : `p.${a("status")} = 'pending'`})
${
  parts
    ? `      and ${existing.first} <= ${halfDays(starts, ends, "v_start", "v_end").last} and ${halfDays(starts, ends, "v_start", "v_end").first} <= ${existing.last}
`
    : `      and daterange(r.${q("startsOn")}, r.${q("endsOn")}, '[]') && daterange(${starts}, ${ends}, '[]')
`
}${
    !parts && ctx.has("requests", "partial")
      ? `      and not (r.${q("partial")} = 'morning' and v_partial = 'afternoon')
      and not (r.${q("partial")} = 'afternoon' and v_partial = 'morning')
`
      : ""
  }  ) then
    ${fail("LEAVE_OVERLAP", "this overlaps another leave request", "23P01")}
  end if;`;

  // options.approvalOwner "employee": the request's employee is the approval's
  // requester, and a manager step asks their manager.
  const byEmployee = leaveApprovalOwner(ctx, owner.employee) === "employee";

  // Whether v_row is approved at once: its type needs no approval
  // (autoApprove), or the app's options.approvalRequired answers false.
  const required = appFunction(ctx, "blocks.leave.options", "approvalRequired");

  const atOnce = [
    ...(auto ? [`v_type.${ty("autoApprove")}`] : []),
    ...(required === undefined
      ? []
      : [
          `not coalesce(${required}(v_row.${q("tenant")}, v_row.${q("id")}), true)`,
        ]),
  ].join(" or ");

  // The app function runs once per request: its answer decides both whether
  // an approval is filed and whether the leave is booked at once.
  const atOnceVar = atOnce === "" ? "" : "\n  v_at_once boolean;";

  const decideAtOnce =
    atOnce === "" ? "" : `\n  v_at_once := coalesce(${atOnce}, false);`;

  // Opens the approval of v_row for v_type, unless neither the block nor any
  // tenant approval policy requires one.
  const openApproval = (tenant: string): string => {
    if (approvals === undefined) {
      return decideAtOnce;
    }

    const resolve = `
  v_payload := jsonb_build_object('userId', ${owner.employee ? "v_user, 'employeeId', v_owner" : "v_me"}, 'typeId', v_type.${ty("id")}, 'type', v_type.${ty("name")}, 'startsOn', v_row.${q("startsOn")}, 'endsOn', v_row.${q("endsOn")}, 'amount', v_amount::text, 'unit', v_type.${ty("unit")});
  v_policy := ${approvals.fn("approval_block_policy")}(
    ${tenant}, ${sqlString(leaveApprovalSubject(ctx))}, 'approve', v_payload,
    ${sqlString(policy)}::jsonb${byEmployee ? " || jsonb_build_object('managerOf', v_owner::text)" : ""},
    ${atOnce === "" ? "true" : "not v_at_once"}
  );
  if v_policy is not null then${atOnce === "" ? "" : "\n    v_at_once := false;"}
    v_request := ${approvals.fn("open_approval")}(
      ${tenant}, ${sqlString(leaveApprovalSubject(ctx))}, v_row.${q("id")}::text, 'approve',
      v_policy, ${or("requests", "v_row", "note")}, v_payload${byEmployee ? ",\n      v_user, true" : ""}
    );
    update ${requests} x set ${q("approval")} = (v_request ->> 'id')::uuid
      where x.${q("id")} = v_row.${q("id")}
      returning * into v_row;${loadApproval.replaceAll("\n  ", "\n    ")}
  end if;`;

    return atOnce === "" ? resolve : `${decideAtOnce}${resolve}`;
  };

  // Books v_row at once when it needs no approval.
  const autoApproved =
    atOnce === ""
      ? ""
      : `
  if v_at_once then
    perform ${fn("approve_leave_request")}(v_row.${q("id")});
    select * into v_row from ${requests} x where x.${q("id")} = v_row.${q("id")};
  end if;`;

  // Takes back (sign 1) or books (sign -1) the taken leave of request row.
  const taken = (row: string, sign: 1 | -1, note?: string): string =>
    appBalances && sign === 1
      ? `
    ${unpostTaken(ctx, `${row}.${q("id")}`)}`
      : `
    perform ${fn("leave_post")}(${row}.${q("tenant")}, ${row}.${owner.column}, ${row}.${q("type")}, 'taken', ${sign === 1 ? "" : "-"}${row}.${q("amount")}, ${period(row)}, ${row}.${q("id")}${note === undefined ? "" : `, ${sqlString(note)}`})
    from ${types} t where t.${ty("id")} = ${row}.${q("type")} and t.${ty("tracked")};`;

  // ", v_old.<column>" when the requests table has the column.
  const copied = (logical: string): string =>
    has("requests", logical) ? `, v_old.${q(logical)}` : "";

  const ownerFromRow = owner.employee
    ? `
  v_owner := v_row.${q("employee")};
  v_user := ${owner.userOf(`v_row.${q("employee")}`)};`
    : `
  v_me := v_row.${q("user")};`;

  const reapproveOwn = ctx.flag("reapprove", false);
  const reapproveKey = ctx.namedKey("reapprove");
  const reapproves = reapproveOwn || reapproveKey !== undefined;

  const reapproveHolder =
    reapproveKey === undefined
      ? "false"
      : ctx.can("tenant", `v_row.${q("tenant")}`, sqlString(reapproveKey));

  const updateBase = `uuid, date, date, text, numeric, text${parts ? ", text, text" : ""}`;

  const keepParts = (part: "start" | "end"): string =>
    `coalesce(update_leave_request.${part}_part, case when update_leave_request.partial is null then ${part === "start" ? leaveStartPart(ctx, "v_old") : leaveEndPart(ctx, "v_old")} end)`;

  const editFunctions = `\n${sqlFunction({
    comment: `-- Changes a pending or approved request: its dates, parts of the day,
-- hours, note or extra columns. What it leaves null keeps its value, and an
-- empty note clears it. The requester changes a pending request, which goes
-- back to approval; a manager also changes approved leave, which is booked
-- again for the new amount, so leave can be shortened. With reapprove, the
-- requester sends approved leave back to approval only before it starts.`,
    drops: [extra.drop(fn("update_leave_request"), updateBase).trimEnd()],
    name: fn("update_leave_request"),
    args: `request_id uuid, starts_on date default null, ends_on date default null, partial text default null, hours numeric default null, note text default null${parts ? ", start_part text default null, end_part text default null" : ""}${extra.param}`,
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_me uuid;${owner.declare}
  v_row ${requests}%rowtype;
  v_old ${requests}%rowtype;
  v_type ${types}%rowtype;
  v_partial text;${parts ? "\n  v_start text;\n  v_end text;" : ""}
  v_amount numeric;
  v_manager boolean;${reapproves ? "\n  v_holder boolean;\n  v_reapprove boolean;" : ""}
  v_status text;
  v_starts date;
  v_ends date;${approvalVar}${approvals === undefined ? "" : "\n  v_request jsonb;\n  v_payload jsonb;\n  v_policy jsonb;"}${atOnceVar}
begin
  ${loadRecord(`select * into v_row from ${requests} x where x.${q("id")} = update_leave_request.request_id for update;`, fail("LEAVE_REQUEST_NOT_FOUND", "leave request not found", "P0002"), `${hideRequest("v_row")}${loadApproval}`)}
  v_old := v_row;
  v_manager := ${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${q("tenant")}`, manage)}${owner.employee ? ` or ${owner.manages(`v_row.${q("tenant")}`, `v_row.${q("employee")}`)}` : ""};
${reapproves ? `  v_holder := ${reapproveHolder};\n` : ""}  if not (v_manager${reapproves ? " or v_holder" : ""} or coalesce(${owner.requester("v_row")} = auth.uid(), false)) then
    ${forbidden("not allowed to change this leave request")}
  end if;
  v_status := ${status("v_row", approvals === undefined ? "v_row" : "v_approval")};
  if v_status not in ('pending', 'approved') then
    ${conflict("LEAVE_REQUEST_CLOSED", "only a pending or approved leave request changes")}
  end if;${
    reapproves
      ? `
  v_reapprove := v_status = 'approved' and not v_manager;
  if v_reapprove and not (v_holder${reapproveOwn ? ` or coalesce(${owner.requester("v_row")} = auth.uid(), false)` : ""}) then
    ${forbidden("approved leave is changed by a manager")}
  end if;
  if v_reapprove and v_row.${q("startsOn")} <= current_date then
    ${forbidden("leave that has started can only be changed by a manager")}
  end if;`
      : `
  if v_status = 'approved' and not v_manager then
    ${forbidden("approved leave is changed by a manager")}
  end if;`
  }
  select * into v_type from ${types} x where x.${ty("id")} = v_row.${q("type")};${ownerFromRow}
  v_starts := coalesce(update_leave_request.starts_on, v_row.${q("startsOn")});
  v_ends := coalesce(update_leave_request.ends_on, v_row.${q("endsOn")});
  if v_ends < v_starts then
    ${invalid("ends_on must be on or after starts_on")}
  end if;
  v_partial := coalesce(update_leave_request.partial, (${leavePartial(ctx, "v_old")})::text);
${measure({
  starts: "v_starts",
  ends: "v_ends",
  hours: `coalesce(update_leave_request.hours, case when v_type.${ty("unit")} = 'hours' then v_old.${q("amount")} end)`,
  startPart: parts ? keepParts("start") : "null",
  endPart: parts ? keepParts("end") : "null",
})}
  if v_amount <= 0 then
    ${invalid("the request covers no working days")}
  end if;${
    ctx.has("requests", "note")
      ? ""
      : `
  if nullif(trim(update_leave_request.note), '') is not null then
    ${fail("LEAVE_NOTE_UNSUPPORTED", "this leave requests table has no note column", "22023")}
  end if;`
  }
  perform pg_advisory_xact_lock(hashtextextended('leave:' || v_row.${q("tenant")}::text || ':' || ${me}::text, 0));
${overlapCheck(`v_row.${q("tenant")}`, "v_starts", "v_ends", `v_row.${q("id")}`)}${
      allowNegative
        ? ""
        : `
  if v_type.${ty("tracked")} and ${fn("leave_available")}(v_row.${q("tenant")}, ${me}, v_type.${ty("id")}, ${appBalances ? "v_starts" : "extract(year from v_starts)::integer"})
    + (case when extract(year from v_old.${q("startsOn")}) = extract(year from v_starts) then v_old.${q("amount")} else 0 end) < v_amount then
    ${fail("LEAVE_BALANCE_EXCEEDED", "this request is more than the available balance", "23514")}
  end if;`
    }
  if v_status = 'approved' then${taken("v_old", 1, "changed")}
  end if;
  update ${requests} x set ${q("startsOn")} = v_starts, ${q("endsOn")} = v_ends${ctx.has("requests", "partial") ? `, ${q("partial")} = ${ctx.cast("requests", "partial", "v_partial")}` : ""}${parts ? `, ${q("startPart")} = ${ctx.cast("requests", "startPart", "v_start")}, ${q("endPart")} = ${ctx.cast("requests", "endPart", "v_end")}` : ""}, ${q("amount")} = v_amount${ctx.has("requests", "note") ? `, ${q("note")} = case when update_leave_request.note is null then x.${q("note")} else nullif(trim(update_leave_request.note), '') end` : ""}, ${q("updatedAt")} = now()${reapproves ? `, ${q("approvedAt")} = case when v_reapprove then null else x.${q("approvedAt")} end${statusMode ? `${decision("decidedBy", `case when v_reapprove then null else x.${q("decidedBy")} end`)}${decision("decisionNote", `case when v_reapprove then null else x.${q("decisionNote")} end`)}` : ""}` : ""}${updateExtraColumns(requests, extras, "update_leave_request.fields")}
    where x.${q("id")} = v_row.${q("id")}
    returning * into v_row;
  if v_status = 'approved'${reapproves ? " and not v_reapprove" : ""} then${taken("v_row", -1)}
  end if;${
    approvals === undefined
      ? reapproves && autoApproved !== ""
        ? `
  if v_reapprove then${decideAtOnce.replaceAll("\n  ", "\n    ")}${autoApproved.replaceAll("\n  ", "\n    ")}
  end if;`
        : ""
      : `
  if v_status = 'pending'${reapproves ? " or v_reapprove" : ""} then
    update ${ar} p set ${a("status")} = 'cancelled', ${a("decidedAt")} = now()
      where p.${a("id")} = v_row.${q("approval")} and p.${a("status")} = 'pending';${openApproval(`v_row.${q("tenant")}`).replaceAll("\n  ", "\n    ")}${autoApproved.replaceAll("\n  ", "\n    ")}
  end if;`
  }
  ${requestRecord("leave_request.updated", "v_row", "changed leave")}
  return ${requestJson("v_row", approvalRow)};
end;`,
    access: {
      kind: "user",
      signature: `${fn("update_leave_request")}(${updateBase}${extra.type})`,
    },
  })}\n\n${sqlFunction({
    comment: `-- Takes a gap out of approved leave, such as sick days during a holiday:
-- the request ends before the gap and a new approved request takes the days
-- after it. Needs a manager.`,
    name: fn("split_leave_request"),
    args: "request_id uuid, gap_starts date, gap_ends date",
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_old ${requests}%rowtype;
  v_row ${requests}%rowtype;
  v_type ${types}%rowtype;
  v_partial text := 'full';${parts ? "\n  v_start text;\n  v_end text;" : ""}
  v_amount numeric;${approvals === undefined ? "" : `\n  v_approval ${ar}%rowtype;`}
begin
  ${loadRecord(`select * into v_old from ${requests} x where x.${q("id")} = split_leave_request.request_id for update;`, fail("LEAVE_REQUEST_NOT_FOUND", "leave request not found", "P0002"), hideRequest("v_old"))}
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_old.${q("tenant")}`, manage)}${owner.employee ? ` or ${owner.manages(`v_old.${q("tenant")}`, `v_old.${q("employee")}`)}` : ""}) then
    ${forbidden("approved leave is split by a manager")}
  end if;
  if v_old.${q("approvedAt")} is null or v_old.${q("cancelledAt")} is not null then
    ${conflict("LEAVE_REQUEST_CLOSED", "only approved leave is split")}
  end if;
  select * into v_type from ${types} x where x.${ty("id")} = v_old.${q("type")};
  if v_type.${ty("unit")} = 'hours' then
    ${invalid("leave in hours isn't split")}
  end if;
  if split_leave_request.gap_starts is null or split_leave_request.gap_ends is null
    or split_leave_request.gap_ends < split_leave_request.gap_starts
    or split_leave_request.gap_starts <= v_old.${q("startsOn")} or split_leave_request.gap_ends >= v_old.${q("endsOn")} then
    ${invalid("the gap lies inside the leave with days on both sides; shorten leave with update_leave_request")}
  end if;
${measure({
  starts: "(split_leave_request.gap_ends + 1)",
  ends: `v_old.${q("endsOn")}`,
  hours: "null",
  startPart: "'full'",
  endPart: leaveEndPart(ctx, "v_old"),
})}
  perform ${fn("update_leave_request")}(v_old.${q("id")}, ends_on => split_leave_request.gap_starts - 1${parts ? ", end_part => 'full'" : ", partial => 'full'"});
  insert into ${requests} (${q("tenant")}, ${ownerColumns}, ${q("type")}, ${q("startsOn")}, ${q("endsOn")}${also("requests", "partial")}${parts ? `, ${q("startPart")}, ${q("endPart")}` : ""}, ${q("amount")}${also("requests", "note")}${also("requests", "approval")}, ${q("approvedAt")}${statusMode ? `${also("requests", "decidedBy")}${also("requests", "decisionNote")}` : ""}${extras.map((x) => `, ${x.ident}`).join("")})
  values (v_old.${q("tenant")}, ${ownerColumns
    .split(", ")
    .map((column) => `v_old.${column}`)
    .join(
      ", ",
    )}, v_old.${q("type")}, split_leave_request.gap_ends + 1, v_old.${q("endsOn")}${ctx.has("requests", "partial") ? `, ${ctx.cast("requests", "partial", "v_partial")}` : ""}${parts ? `, ${ctx.cast("requests", "startPart", "v_start")}, ${ctx.cast("requests", "endPart", "v_end")}` : ""}, v_amount${copied("note")}${copied("approval")}, v_old.${q("approvedAt")}${statusMode ? `${copied("decidedBy")}${copied("decisionNote")}` : ""}${extras.map((x) => `, v_old.${x.ident}`).join("")})
  returning * into v_row;${taken("v_row", -1).replaceAll("\n    ", "\n  ")}${approvals === undefined ? "" : `\n  select * into v_approval from ${ar} x where x.${a("id")} = v_row.${q("approval")};`}
  ${requestRecord("leave_request.split", "v_row", "split leave")}
  return jsonb_build_object(
    'request', (select ${requestJson("x", approvals === undefined ? "" : "v_approval")} from ${requests} x where x.${q("id")} = v_old.${q("id")}),
    'split', ${requestJson("v_row", approvals === undefined ? "" : "v_approval")}
  );
end;`,
    access: {
      kind: "user",
      signature: `${fn("split_leave_request")}(uuid, date, date)`,
    },
  })}\n`;

  const { listSql, pageSql } = leaveQueryFunctionsSql({
    ctx,
    owner,
    types,
    requests,
    ty,
    q,
    fn,
    request,
    read,
    idType,
    listBase,
    approvalVar,
    approvalRow,
    loadApproval,
    joinApproval,
    status,
    requestJson,
    mineRow,
    noteReader,
    forbidden,
    invalid,
  });

  const workingDaysSql = sqlFunction({
    comment: `-- The working days (options.workingDays) from one date to another, inclusive.
-- Whole weeks count at once and only the last part week is walked, so a long
-- range costs no more than a short one.`,
    name: fn("leave_working_days"),
    args: "starts_on date, ends_on date",
    returns: "integer",
    language: "sql",
    volatility: "immutable",
    body: `  select case
    when leave_working_days.starts_on is null or leave_working_days.ends_on is null
      or leave_working_days.ends_on < leave_working_days.starts_on then 0
    else (leave_working_days.ends_on - leave_working_days.starts_on + 1) / 7 * ${String(workingDaysOf(ctx).length)}
      + (select count(*)::integer
        from generate_series(0, (leave_working_days.ends_on - leave_working_days.starts_on + 1) % 7 - 1) d
        where extract(isodow from leave_working_days.starts_on + d)::integer = any (${working}))
  end`,
    access: {
      kind: "user",
      signature: `${fn("leave_working_days")}(date, date)`,
    },
  });

  const upsertTypeSql = sqlFunction({
    comment: `-- Creates or updates a leave type by key. Without a key column, key is the
-- id of the type to update, and any other key creates one. auto_approve:
-- its requests need no approval.`,
    drops: [
      `drop function if exists ${fn("upsert_leave_type")}(${idType}, text, text, text, boolean, boolean, numeric, numeric, text);`,
    ],
    name: fn("upsert_leave_type"),
    args: `tenant ${idType}, key text, name text, unit text default 'days', paid boolean default true, tracked boolean default true, allowance numeric default null, carryover_max numeric default null, color text default null, auto_approve boolean default null`,
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_row ${types}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "upsert_leave_type.tenant", manage)}) then
    ${forbidden("not allowed to manage leave types")}
  end if;${typeUnsupported("allowance", "upsert_leave_type.allowance", "allowance")}${typeUnsupported("carryoverMax", "upsert_leave_type.carryover_max", "carryover")}${typeUnsupported("color", "upsert_leave_type.color", "color")}${
    auto
      ? ""
      : `
  if upsert_leave_type.auto_approve is not null then
    ${fail("LEAVE_AUTO_APPROVE_UNSUPPORTED", "this leave types table has no auto_approve column", "22023")}
  end if;`
  }
${typeUpsert}
  return ${typeJson("v_row")};
end;`,
    access: {
      kind: "user",
      signature: `${fn("upsert_leave_type")}(${idType}, text, text, text, boolean, boolean, numeric, numeric, text, boolean)`,
    },
  });

  const listTypesSql = sqlFunction({
    name: fn("list_leave_types"),
    args: `tenant ${idType}, archived boolean default false`,
    returns: "jsonb",
    language: "sql",
    volatility: "stable",
    security: "invoker",
    body: `  select coalesce(jsonb_agg(${typeJson("x")} order by x.${ty("name")}), '[]'::jsonb)
  from ${types} x
  where x.${ty("tenant")} = list_leave_types.tenant
    and (coalesce(list_leave_types.archived, false) or x.${ty("archivedAt")} is null)`,
    access: {
      kind: "user",
      signature: `${fn("list_leave_types")}(${idType}, boolean)`,
    },
  });

  const requestLeaveSql = sqlFunction({
    comment: `-- Asks for leave and opens its approval. A day type books working days
-- (half a day for a morning or afternoon); an hours type books hours.
-- Without options.allowNegative the request can't exceed the balance of
-- the period it starts in. fields: the extra columns to set.`,
    drops: [
      ...(requestTypes === requestBase
        ? []
        : [dropSignatures(fn("request_leave"), requestBase)]),
      extra.drop(fn("request_leave"), requestTypes).trimEnd(),
    ],
    name: fn("request_leave"),
    args: `tenant ${idType}, type_id uuid, starts_on date, ends_on date, partial text default 'full', hours numeric default null, note text default null${requestParams}${extra.param}`,
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_type ${types}%rowtype;
  v_partial text := coalesce(request_leave.partial, 'full');${parts ? "\n  v_start text;\n  v_end text;" : ""}${owner.declare}
  v_amount numeric;
  v_row ${requests}%rowtype;${approvalVar}${approvals === undefined ? "" : "\n  v_request jsonb;\n  v_payload jsonb;\n  v_policy jsonb;"}${atOnceVar}
begin
${
  owner.employee
    ? `  ${owner.resolve("request_leave.tenant", "null", "request_leave.employee_id")}
  if v_owner is null then
    ${fail("LEAVE_EMPLOYEE_INVALID", "no employee record for that member in this organization", "22023")}
  end if;
  if v_me is not null and v_user = v_me then
    if not ${ctx.can("tenant", "request_leave.tenant", request)} then
      ${forbidden("not allowed to request leave here")}
    end if;
  elsif not (${SERVICE_CALLER} or ${ctx.can("tenant", "request_leave.tenant", manage)} or ${owner.manages("request_leave.tenant", "v_owner")}) then
    ${forbidden("not allowed to request leave for another employee")}
  end if;`
    : `  if v_me is null or not ${ctx.can("tenant", "request_leave.tenant", request)} then
    ${forbidden("not allowed to request leave here")}
  end if;`
}
  ${loadRecordUnguarded(
    `select * into v_type from ${types} x
    where x.${ty("id")} = request_leave.type_id and x.${ty("tenant")} = request_leave.tenant and x.${ty("archivedAt")} is null;`,
    fail("LEAVE_TYPE_NOT_FOUND", "leave type not found", "P0002"),
    "organization argument",
  )}
  if request_leave.starts_on is null or request_leave.ends_on is null or request_leave.ends_on < request_leave.starts_on then
    ${invalid("ends_on must be on or after starts_on")}
  end if;
${measure({
  starts: "request_leave.starts_on",
  ends: "request_leave.ends_on",
  hours: "request_leave.hours",
  startPart: "request_leave.start_part",
  endPart: "request_leave.end_part",
})}
  if v_amount <= 0 then
    ${invalid("the request covers no working days")}
  end if;${
    ctx.installed("periods")
      ? `
  if not ${ctx.of("periods").fn("period_is_open")}(request_leave.tenant, 'leave_year', request_leave.starts_on) then ${fail("LEAVE_PERIOD_CLOSED", "the leave year of this request is locked or closed", "55000")} end if;`
      : ""
  }${
    ctx.has("requests", "note")
      ? ""
      : `
  if nullif(trim(request_leave.note), '') is not null then
    ${fail("LEAVE_NOTE_UNSUPPORTED", "this leave requests table has no note column", "22023")}
  end if;`
  }
  perform pg_advisory_xact_lock(hashtextextended('leave:' || request_leave.tenant::text || ':' || ${me}::text, 0));
${overlapCheck("request_leave.tenant", "request_leave.starts_on", "request_leave.ends_on")}${balanceCheck}
  ${ctx.hook("before_leave_request", [
    [idType, "request_leave.tenant"],
    ["uuid", `v_type.${ty("id")}`],
    ["date", "request_leave.starts_on"],
    ["date", "request_leave.ends_on"],
    ["numeric", "v_amount"],
  ])}
  insert into ${requests} (${q("tenant")}, ${ownerColumns}, ${q("type")}, ${q("startsOn")}, ${q("endsOn")}${also("requests", "partial")}${parts ? `, ${q("startPart")}, ${q("endPart")}` : ""}, ${q("amount")}${also("requests", "note")}${inserted.columns})
  values (request_leave.tenant, ${ownerValues}, v_type.${ty("id")}, request_leave.starts_on, request_leave.ends_on${ctx.has("requests", "partial") ? `, ${ctx.cast("requests", "partial", "v_partial")}` : ""}${parts ? `, ${ctx.cast("requests", "startPart", "v_start")}, ${ctx.cast("requests", "endPart", "v_end")}` : ""}, v_amount${alsoValue("requests", "note", "nullif(trim(request_leave.note), '')")}${inserted.values})
  returning * into v_row;${openApproval("request_leave.tenant")}
  ${requestRecord("leave_request.requested", "v_row", "requested leave")}${autoApproved}
  ${ctx.hook("after_leave_request", [["uuid", `v_row.${q("id")}`]])}
  return ${requestJson("v_row", approvalRow)};
end;`,
    access: {
      kind: "user",
      signature: `${fn("request_leave")}(${requestTypes}${extra.type})`,
    },
  });

  const approveLeaveSql = sqlFunction({
    comment: `-- Books the leave once the approval is final: approved_at and, for a
-- tracked type, a taken entry. Approvals calls it; it isn't granted to anyone.`,
    name: fn("approve_leave_request"),
    args: "request_id uuid",
    returns: "void",
    language: "plpgsql",
    security: "definer",
    body: `declare
  v_row ${requests}%rowtype;
begin
  ${requireTouched(
    `update ${requests} x set ${q("approvedAt")} = now(), ${q("updatedAt")} = now()
    where x.${q("id")} = approve_leave_request.request_id and x.${q("approvedAt")} is null and x.${q("cancelledAt")} is null
    returning * into v_row;`,
    "return;",
  )}
  perform ${fn("leave_post")}(v_row.${q("tenant")}, v_row.${owner.column}, v_row.${q("type")}, 'taken', -v_row.${q("amount")}, ${period("v_row")}, v_row.${q("id")})
  from ${types} t where t.${ty("id")} = v_row.${q("type")} and t.${ty("tracked")};
  ${requestRecord("leave_request.approved", "v_row", "approved leave")}
end;`,
    access: {
      kind: "internal",
      signature: `${fn("approve_leave_request")}(uuid)`,
    },
  });

  const cancelLeaveSql = sqlFunction({
    comment: `-- Cancels a request: the requester before it starts, or a manager any
-- time. A pending approval is cancelled with it; approved leave goes back
-- to the balance.`,
    name: fn("cancel_leave_request"),
    args: "request_id uuid",
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `declare
  v_row ${requests}%rowtype;${approvalVar}
  v_manager boolean;
begin
  ${loadRecord(`select * into v_row from ${requests} x where x.${q("id")} = cancel_leave_request.request_id for update;`, fail("LEAVE_REQUEST_NOT_FOUND", "leave request not found", "P0002"), hideRequest("v_row"))}
  v_manager := ${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${q("tenant")}`, manage)}${owner.employee ? ` or ${owner.manages(`v_row.${q("tenant")}`, `v_row.${q("employee")}`)}` : ""};
  if not (v_manager or coalesce(${owner.requester("v_row")} = auth.uid(), false)) then
    ${forbidden("not allowed to cancel this leave request")}
  end if;
  if v_row.${q("cancelledAt")} is not null then
    ${conflict("LEAVE_REQUEST_CLOSED", "this leave request is already cancelled")}
  end if;${
    rejections
      ? `
  if v_row.${q("approvedAt")} is null and v_row.${q("rejectedAt")} is not null then
    ${conflict("LEAVE_REQUEST_CLOSED", "this leave request was rejected")}
  end if;`
      : ""
  }
  if not v_manager and v_row.${q("approvedAt")} is not null and v_row.${q("startsOn")} <= current_date then
    ${forbidden("leave that has started can only be cancelled by a manager")}
  end if;
${
  approvals === undefined
    ? ""
    : `  update ${ar} p set ${a("status")} = 'cancelled', ${a("decidedAt")} = now()
    where p.${a("id")} = v_row.${q("approval")} and p.${a("status")} = 'pending';
`
}  if v_row.${q("approvedAt")} is not null then
    ${
      appBalances
        ? unpostTaken(ctx, `v_row.${q("id")}`)
        : `perform ${fn("leave_post")}(v_row.${q("tenant")}, v_row.${owner.column}, v_row.${q("type")}, 'taken', v_row.${q("amount")}, ${period("v_row")}, v_row.${q("id")}, 'cancelled')
    from ${types} t where t.${ty("id")} = v_row.${q("type")} and t.${ty("tracked")};`
    }
  end if;
  update ${requests} x set ${q("cancelledAt")} = now()${ctx.has("requests", "cancelledBy") ? `, ${q("cancelledBy")} = auth.uid()` : ""}, ${q("updatedAt")} = now()
    where x.${q("id")} = v_row.${q("id")}
    returning * into v_row;${loadApproval}
  ${requestRecord("leave_request.cancelled", "v_row", "cancelled leave")}
  return ${requestJson("v_row", approvalRow)};
end;`,
    access: { kind: "user", signature: `${fn("cancel_leave_request")}(uuid)` },
  });

  return `${schemaPreamble(ctx)}
${owner.helper}${tables}${employeeKey}${appBalances ? leaveBalanceFunctions(ctx, { owner, pending }) : leaveLedgerFunctions(ctx, { owner, pending })}
${workingDaysSql}

${upsertTypeSql}

${typeArchiveFunctions({ ctx, fail, forbidden, manage, read, request, typeJson })}

${listTypesSql}

${requestLeaveSql}

${approveLeaveSql}
${decidedFunction}
${cancelLeaveSql}
${statusMode ? decide : selfDecides}${editFunctions}${leaveFeed(ctx)}${leaveCalendar(ctx, read, mineRow)}
${listSql}

${pageSql}${periodFunctions(ctx, joinApproval("r", "ap"), pendingIn("r", "ap"))}
`;
}

const REQUIRES = ["memberships", "permissions", "approvals", "ledger"] as const;

export const LEAVE: BlockSqlDefinition = {
  contributes: LEAVE_CONTRIBUTES,
  internal: INTERNAL,
  name: "leave",
  providerOptional: {
    approverFor:
      "lets the users the provider names decide a request, such as out of office covers and delegations",
    managedUsers:
      "counts the people a caller manages through the provider as that caller's reports",
  },
  scopes: ["tenant"],
  title: "Leave",
  description:
    'Leave types, requests that go through approvals, and a balance ledger per member and year with accruals, adjustments and a year-end carryover. With employees, requests carry the employee_id of their member, or belong to an employee with owner "employee". Balances can live in the app\'s own table of signed amounts instead of the ledger.',
  requires: [...REQUIRES],
  dependencies: (layout) => leaveDependencies(REQUIRES, layout),
  integrates: INTEGRATES,
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: LEAVE_NAMES,
  contract: leaveContract,
  build,
  seeds: leaveSeeds,
};
