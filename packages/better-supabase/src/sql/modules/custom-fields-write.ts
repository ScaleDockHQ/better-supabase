import type { BlockSqlContext } from "../context.ts";
import type { Subject } from "../subjects.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";

const FIELD_ACTIONS: readonly string[] = ["fields", "write"];

const OTHER_TYPES = "*";

interface FieldWriteChecks {
  readonly registered: readonly (readonly [string, string])[];
  readonly mapped: readonly (readonly [string, string])[];
  readonly other: string | undefined;
}

function valueWriteOption(
  ctx: BlockSqlContext,
): readonly (readonly [string, string])[] {
  const value = ctx.option("valueWrite");
  const where = "blocks.custom-fields.options.valueWrite";

  if (value === undefined) {
    return [];
  }

  if (!isRecord(value)) {
    throw new TypeError(
      `${where} must be an object of record type to permission key`,
    );
  }

  return Object.entries(value).map(([type, key]) => {
    if (typeof key !== "string" || key.trim() === "") {
      throw new TypeError(`${where}.${type} must be a permission key`);
    }

    return [type, key] as const;
  });
}

function fieldWriteChecks(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
): FieldWriteChecks {
  const options = valueWriteOption(ctx);

  const registered = ctx.installed("subjects")
    ? subjects.flatMap(([type]) => {
        const permissions = ctx.subjects[type]?.permissions ?? {};

        const action = FIELD_ACTIONS.find((name) =>
          Object.hasOwn(permissions, name),
        );

        return action === undefined ? [] : [[type, action] as const];
      })
    : [];

  const checked = new Set(registered.map(([type]) => type));

  const mapped = options.filter(([type]) => type !== OTHER_TYPES);

  const twice = mapped.find(([type]) => checked.has(type));

  if (twice !== undefined) {
    throw new TypeError(
      `blocks.custom-fields.options.valueWrite.${twice[0]}: recordTypes.${twice[0]}.permissions already decides field writes through can_subject; remove the entry`,
    );
  }

  return {
    registered,
    mapped,
    other: options.find(([type]) => type === OTHER_TYPES)?.[1],
  };
}

export function unguardedFieldTypes(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
): readonly string[] {
  const checks = fieldWriteChecks(ctx, subjects);

  if (checks.other !== undefined) {
    return [];
  }

  const covered = new Set([
    ...checks.registered.map(([type]) => type),
    ...checks.mapped.map(([type]) => type),
  ]);

  return subjects.map(([type]) => type).filter((type) => !covered.has(type));
}

export function fieldValueWrite(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  args: { readonly type: string; readonly id: string; readonly tenant: string },
): string {
  const checks = fieldWriteChecks(ctx, subjects);

  const branches = [
    ...checks.registered.map(
      ([type, action]) =>
        `    when ${sqlString(type)} then coalesce(${ctx.of("subjects").fn("can_subject")}(${args.type}, ${args.id}, ${sqlString(action)}), false)`,
    ),
    ...checks.mapped.map(
      ([type, key]) =>
        `    when ${sqlString(type)} then ${ctx.scope.can(args.tenant, sqlString(key))}`,
    ),
  ];

  const other =
    checks.other === undefined
      ? "false"
      : ctx.scope.can(args.tenant, sqlString(checks.other));

  return branches.length === 0
    ? `(auth.role() = 'service_role' or ${other})`
    : `(auth.role() = 'service_role' or case ${args.type}\n${branches.join("\n")}\n    else ${other}\n  end)`;
}
