import type { BlockSqlContext } from "../context.ts";

import { activeMembership } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { ownerIsEmployee, recordOwner } from "./record-owner.ts";

const WHERE = "blocks.shifts.options";

/** Whether `options.owner` is `employee`. */
export const shiftsByEmployee = (ctx: BlockSqlContext): boolean =>
  ownerIsEmployee(ctx, WHERE);

/**
 * Who works a shift: a member (`owner: "user"`, the default) or a row of the
 * employees block's table (`owner: "employee"`), so people without an account
 * get shifts and availability. Each expression takes and returns SQL.
 */
export interface ShiftPeople {
  readonly employee: boolean;
  /** The person column of `assignments` or `availability`. */
  readonly col: (table: "assignments" | "availability") => string;
  /** The user (uuid, null without an account) behind person `id`. */
  readonly userOf: (id: string) => string;
  /** Whether person `id` belongs to tenant `tenant` and still works there. */
  readonly exists: (tenant: string, id: string) => string;
  /** Whether person `id` is the caller. Never null. */
  readonly isMe: (id: string) => string;
  /** The caller's person id in tenant `tenant`, or null. */
  readonly me: (tenant: string) => string;
  /**
   * A row policy test that the table's person column is the caller, or, in
   * employee mode, an employee the caller manages.
   */
  readonly mine: (table: "assignments" | "availability") => string;
  /** A jsonb array of the user behind `id`, empty when there is none. */
  readonly recipients: (id: string) => string;
  /** The holder type the qualifications block knows the person by. */
  readonly holderType: "member" | "employee";
  /** The helper function employee mode renders, or "". */
  readonly helper: string;
  /** `, 'employeeId', <id>` in employee mode, or "". */
  readonly json: (id: string) => string;
  /** `, 'fromEmployeeId', ..., 'toEmployeeId', ...` of a swap row, or "". */
  readonly swapJson: (row: string) => string;
}

export function shiftPeople(ctx: BlockSqlContext): ShiftPeople {
  const employee = shiftsByEmployee(ctx);

  if (!employee) {
    for (const table of ["assignments", "availability"] as const) {
      if (!ctx.has(table, "user")) {
        throw new TypeError(
          `blocks.shifts.columns.${table}.user can be null only with ${WHERE}.owner "employee"`,
        );
      }
    }

    const members = ctx.of("memberships");
    const m = (column: string): string => members.col("memberships", column);

    return {
      employee,
      col: (table) => ctx.col(table, "user"),
      userOf: (id) => id,
      exists: (tenant, id) =>
        `exists (select 1 from ${members.table("memberships")} mm where mm.${m("tenant")} = ${tenant} and mm.${m("user")} = ${id}${activeMembership(members, "mm")})`,
      isMe: (id) => `coalesce(${id} = auth.uid(), false)`,
      me: () => "(select auth.uid())",
      mine: (table) => `${ctx.col(table, "user")} = (select auth.uid())`,
      recipients: (id) => `jsonb_build_array(${id})`,
      holderType: "member",
      helper: "",
      json: () => "",
      swapJson: () => "",
    };
  }

  if (ctx.of("employees").mode === "custom") {
    throw new TypeError(
      `${WHERE}.owner "employee" needs the employees block's tables`,
    );
  }

  if (ctx.installed("qualifications")) {
    const holders = ctx.of("qualifications").list("holderTypes", []);

    if (!holders.includes("employee")) {
      throw new TypeError(
        `${WHERE}.owner "employee" checks qualifications by employee, so blocks.qualifications.options.holderTypes must include "employee"`,
      );
    }
  }

  const owner = recordOwner(ctx, {
    block: "shifts",
    table: "assignments",
    noun: "assignment",
    helper: "shift_is_mine",
    key: ctx.permission("request", moduleOperations("shifts").request),
  });

  if (!ctx.has("availability", "employee")) {
    throw new TypeError(
      `${WHERE}.owner "employee" keeps the employee on every availability row, so columns.availability.employee can't be null`,
    );
  }

  const staff = ctx.of("employees");
  const e = (column: string): string => staff.col("employees", column);
  const employees = staff.table("employees");
  const helper = ctx.fn("shift_is_mine");

  const current = staff.has("employees", "status")
    ? ` and se.${e("status")}::text <> 'offboarded'`
    : "";

  return {
    employee,
    col: (table) => ctx.col(table, "employee"),
    userOf: owner.userOf,
    exists: (tenant, id) =>
      `exists (select 1 from ${employees} se where se.${e("tenant")} = ${tenant} and se.${e("id")} = ${id}${current})`,
    isMe: (id) => `coalesce(${owner.userOf(id)} = (select auth.uid()), false)`,
    me: (tenant) =>
      `(select sm.${e("id")} from ${employees} sm where sm.${e("tenant")} = ${tenant} and sm.${e("user")} = (select auth.uid()) limit 1)`,
    mine: (table) =>
      `${helper}(${ctx.col(table, "tenant")}, ${ctx.col(table, "employee")})`,
    recipients: (id) =>
      `coalesce((select jsonb_build_array(sr.${e("user")}) from ${employees} sr where sr.${e("id")} = ${id} and sr.${e("user")} is not null), '[]'::jsonb)`,
    holderType: "employee",
    helper: owner.helper,
    json: (id) => `, 'employeeId', ${id}`,
    swapJson: (row) =>
      `, 'fromEmployeeId', ${row}.${ctx.col("swaps", "fromUser")}, 'toEmployeeId', ${row}.${ctx.col("swaps", "toUser")}`,
  };
}
