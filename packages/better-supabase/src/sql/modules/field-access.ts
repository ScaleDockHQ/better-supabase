import type { ResolvedFieldRule } from "../../core/field-access.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import {
  FIELD_ACCESS_COLUMN,
  FIELD_NOT_WRITABLE_HINT,
  maskedViewName,
  resolveFieldRules,
} from "../../core/field-access.ts";
import { subjectTypeIdent } from "../../core/subject-type.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail, schemaPreamble, triggerGrant, userGrant } from "../shared.ts";
import {
  registeredIdMatches,
  registeredSubjects,
} from "../subject-registry.ts";
import { onSettings } from "../subjects.ts";

const NAMES: BlockSqlNames = { tables: {}, options: [] };

/** A record type with its guarded columns and what the provider already does. */
interface Binding {
  readonly subject: RegisteredSubject;
  readonly rules: readonly ResolvedFieldRule[];
  /** The provider's masked view of the table, when it has one. */
  readonly providerView:
    | { readonly view: string; readonly fieldsColumn: string | undefined }
    | undefined;
  /** The guarded columns of the write trigger: the provider guards the rest. */
  readonly writes: readonly ResolvedFieldRule[];
}

function bindings(ctx: BlockSqlContext): readonly Binding[] {
  const registry = registeredSubjects(ctx.subjects, ctx.naming);

  return Object.entries(onSettings(ctx)).map(([type, settings]) => {
    const where = `blocks.field-access.on.${type}`;
    const subject = registry.find((item) => item.type === type);

    if (subject?.tenant === undefined) {
      throw new TypeError(
        `${where}: register "${type}" with a tenant column in config.recordTypes first`,
      );
    }

    const rules = resolveFieldRules(where, settings);
    const table = `${subject.schema}.${subject.table}`;
    const view = ctx.fieldViews(table);
    const provided = ctx.fieldWrites(table);

    // The provider refuses writes to the columns it lists in the database, so
    // the block guards only the others (ADR 1385).
    const writes = rules.filter(
      (rule) =>
        rule.write !== undefined &&
        (provided === undefined ||
          (provided.columns !== undefined &&
            !provided.columns.includes(rule.column))),
    );

    return {
      subject,
      rules,
      providerView:
        view === undefined
          ? undefined
          : { view: view.view, fieldsColumn: view.fieldsColumn },
      writes,
    };
  });
}

const can = (ctx: BlockSqlContext, tenant: string, key: string): string =>
  ctx.scope.can(tenant, sqlString(key));

/** A `case subject_type` over the bindings, `otherwise` for any other type. */
function byType(
  param: string,
  branches: readonly (readonly [string, string])[],
  otherwise: string,
): string {
  if (branches.length === 0) {
    return otherwise;
  }

  return `case ${param}
${branches.map(([type, sql]) => `    when ${sqlString(type)} then ${sql}`).join("\n")}
    else ${otherwise}
  end`;
}

function permissionsMap(
  ctx: BlockSqlContext,
  binding: Binding,
  tenant: string,
): string {
  const entries = binding.rules.map(
    (rule) =>
      `${sqlString(rule.column)}, jsonb_build_object('read', ${rule.read === undefined ? "true" : can(ctx, tenant, rule.read)}, 'write', ${rule.write === undefined ? "true" : can(ctx, tenant, rule.write)})`,
  );

  return `jsonb_build_object(${entries.join(",\n      ")})`;
}

function maskPatch(
  ctx: BlockSqlContext,
  binding: Binding,
  tenant: string,
): string {
  const masked = binding.rules.filter((rule) => rule.read !== undefined);

  if (masked.length === 0) {
    return "'{}'::jsonb";
  }

  const rows = masked.map(
    (rule) =>
      `(${sqlString(rule.column)}, ${can(ctx, tenant, rule.read ?? "")}, ${rule.mask === undefined ? "null::jsonb" : `to_jsonb(${sqlString(rule.mask)}::text)`})`,
  );

  return `coalesce((select jsonb_object_agg(f.name, f.masked)
      from (values ${rows.join(",\n        ")}) as f (name, allowed, masked)
      where not f.allowed), '{}'::jsonb)`;
}

function view(ctx: BlockSqlContext, binding: Binding): string {
  const { subject } = binding;

  if (binding.providerView !== undefined) {
    return `-- ${subject.type}: the authorization provider's view ${binding.providerView.view} masks reads.`;
  }

  const target = `${sqlIdent(subject.schema)}.${sqlIdent(maskedViewName(subject.table))}`;
  const tenant = `t.${subject.tenant ?? ""}`;
  const type = sqlString(subject.type);

  return `-- ${subject.type}: reads of ${subject.qualified} through this view mask the
-- columns the caller may not read and carry their decisions as ${FIELD_ACCESS_COLUMN}.
-- It runs with the caller's rights, so the table's own policies still decide
-- which rows they see.
create or replace view ${target}
with (security_invoker = true, security_barrier = true) as
select m.*, ${ctx.schema}.field_access_map(${type}, ${tenant}, to_jsonb(t)) as ${sqlIdent(FIELD_ACCESS_COLUMN)}
from ${subject.qualified} t
cross join lateral jsonb_populate_record(t, ${ctx.schema}.field_mask_patch(${type}, ${tenant})) as m;
revoke all on ${target} from public, anon, authenticated;
grant select on ${target} to authenticated;
grant all on ${target} to service_role;`;
}

function writeGuard(ctx: BlockSqlContext, binding: Binding): string {
  const { subject, writes } = binding;

  if (writes.length === 0) {
    return `-- ${subject.type}: the authorization provider guards field writes.`;
  }

  const ident = subjectTypeIdent(subject.type);
  const fn = ctx.fn(`field_access_${ident}`);
  const trigger = ctx.trigger(`field_access_${ident}`);
  const tenant = subject.tenant ?? "";

  const refuse = (rule: ResolvedFieldRule, old: boolean): string => {
    const column = sqlIdent(rule.column);

    const changed = old
      ? `new.${column} is distinct from old.${column}`
      : `new.${column} is not null`;

    return `    if ${changed}
      and not ${can(ctx, `${old ? "old" : "new"}.${tenant}`, rule.write ?? "")} then
      raise exception ${sqlString(`writing ${rule.column} of ${subject.schema}.${subject.table} needs the ${rule.write ?? ""} permission`)}
        using errcode = '42501', hint = '${FIELD_NOT_WRITABLE_HINT}',
          schema = ${sqlString(subject.schema)}, table = ${sqlString(subject.table)}, column = ${sqlString(rule.column)};
    end if;`;
  };

  return `-- ${subject.type}: a signed-in caller who changes a guarded column without its
-- write permission in the row's tenant gets 42501. The service role and the
-- table owner are not checked. On insert a guarded column must stay null
-- unless the caller holds the permission.
create or replace function ${fn}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if tg_op = 'INSERT' then
${writes.map((rule) => refuse(rule, false)).join("\n")}
  else
${writes.map((rule) => refuse(rule, true)).join("\n")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${subject.qualified};
create trigger ${trigger} before insert or update on ${subject.qualified}
  for each row execute function ${fn}();`;
}

function recordBranch(binding: Binding): string {
  const { subject, providerView } = binding;

  const source =
    providerView === undefined
      ? `${sqlIdent(subject.schema)}.${sqlIdent(maskedViewName(subject.table))}`
      : providerView.view
          .split(".")
          .map((part) => sqlIdent(part))
          .join(".");

  const fieldsColumn =
    providerView === undefined
      ? FIELD_ACCESS_COLUMN
      : providerView.fieldsColumn;

  const fields =
    fieldsColumn === undefined
      ? "null::jsonb"
      : `v_row -> ${sqlString(fieldsColumn)}`;

  const strip =
    fieldsColumn === undefined ? "v_row" : `v_row - ${sqlString(fieldsColumn)}`;

  return `if masked_record.subject_type = ${sqlString(subject.type)} then
    select to_jsonb(v) into v_row from ${source} v
    where ${registeredIdMatches(subject, "masked_record.subject_id", "v")}
    limit 1;
    if v_row is null then
      return null;
    end if;
    return jsonb_build_object('record', ${strip}, 'fields', ${fields});
  end if;`;
}

function build(ctx: BlockSqlContext): string {
  const all = bindings(ctx);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;

  const own = all.filter((binding) => binding.providerView === undefined);

  const patch = byType(
    "field_mask_patch.subject_type",
    own.map((binding) => [
      binding.subject.type,
      maskPatch(ctx, binding, "field_mask_patch.tenant"),
    ]),
    "'{}'::jsonb",
  );

  const permissions = byType(
    "field_permissions.subject_type",
    all.map((binding) => [
      binding.subject.type,
      permissionsMap(ctx, binding, "field_permissions.tenant"),
    ]),
    "null::jsonb",
  );

  const rules = all.flatMap((binding) =>
    binding.rules.map(
      (rule) =>
        `jsonb_build_object('subjectType', ${sqlString(binding.subject.type)}, 'column', ${sqlString(rule.column)}, 'read', ${rule.read === undefined ? "null" : sqlString(rule.read)}, 'write', ${rule.write === undefined ? "null" : sqlString(rule.write)}, 'masked', ${String(rule.read !== undefined)}, 'mask', ${rule.mask === undefined ? "null" : sqlString(rule.mask)})`,
    ),
  );

  return `${schemaPreamble(ctx)}
-- Field access: columns of a record type that only callers with a permission
-- read or write. Reads go through a masked view, writes through a trigger.
create or replace function ${fn("field_mask_patch")}(subject_type text, tenant ${idType})
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${patch}
$$;
${userGrant(`${fn("field_mask_patch")}(text, ${idType})`)}

-- The guarded columns of a record type with what the caller may do in a tenant:
-- { "<column>": { "read": boolean, "write": boolean } }.
create or replace function ${fn("field_permissions")}(tenant ${idType}, subject_type text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_map jsonb;
begin
  v_map := ${permissions};
  if v_map is null then
    ${fail("FIELD_ACCESS_TYPE_UNKNOWN", "No field access is declared for this record type", "22023")}
  end if;
  return v_map;
end;
$$;
${userGrant(`${fn("field_permissions")}(${idType}, text)`)}

-- Every column of a row with the caller's decisions: columns the type does not
-- guard are readable and writable, as far as the row's policies allow.
create or replace function ${fn("field_access_map")}(subject_type text, tenant ${idType}, row_data jsonb)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce((
    select jsonb_object_agg(k, '{"read": true, "write": true}'::jsonb)
    from jsonb_object_keys(field_access_map.row_data) as k
  ), '{}'::jsonb) || coalesce(${byType(
    "field_access_map.subject_type",
    all.map((binding) => [
      binding.subject.type,
      permissionsMap(ctx, binding, "field_access_map.tenant"),
    ]),
    "null::jsonb",
  )}, '{}'::jsonb)
$$;
${userGrant(`${fn("field_access_map")}(text, ${idType}, jsonb)`)}

-- One record as the caller may see it: { record, fields }, or null when the
-- table's policies hide it. Runs with the caller's rights.
create or replace function ${fn("masked_record")}(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_row jsonb;
begin
  ${all.map((binding) => recordBranch(binding)).join("\n  ")}
  ${fail("FIELD_ACCESS_TYPE_UNKNOWN", "No field access is declared for this record type", "22023")}
end;
$$;
${userGrant(`${fn("masked_record")}(text, text)`)}

-- The declared rules, for a UI that explains why a column is hidden.
create or replace function ${fn("field_access_rules")}()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${rules.length === 0 ? "'[]'::jsonb" : `jsonb_build_array(\n    ${rules.join(",\n    ")}\n  )`}
$$;
${userGrant(`${fn("field_access_rules")}()`)}
${all.map((binding) => `\n${view(ctx, binding)}\n${writeGuard(ctx, binding)}`).join("\n")}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "field_permissions", args: ["{id}", "text"], returns: "jsonb" },
    { name: "masked_record", args: ["text", "text"], returns: "jsonb" },
    { name: "field_access_rules", args: [], returns: "jsonb" },
  ];
}

export const FIELD_ACCESS: BlockSqlDefinition = {
  name: "field-access",
  scopes: ["tenant"],
  title: "Field access",
  description:
    "Columns of a record type that only callers with a permission read or write: a masked read view with the caller's decisions per field, and a trigger that refuses a write to a guarded column.",
  requires: ["memberships", "permissions", "subjects"],
  target: "schema",
  modes: ["managed"],
  version: 1,
  internal: ["field_mask_patch", "field_access_map"],
  names: NAMES,
  contract,
  build,
};
