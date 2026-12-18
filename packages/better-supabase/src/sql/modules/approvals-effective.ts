import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import {
  approvalConditions,
  approvalConditionSql,
} from "./approvals-conditions.ts";

export const level = (mode: string, steps: string): string =>
  `case when ${mode} = 'authorize' and jsonb_array_length(${steps}) > 0 then 2 when ${mode} = 'confirm' then 1 else 0 end`;

/**
 * Generates `approval_effective_policy(tenant, subject_type, action, subject)`
 * merging any static floor with matching tenant (and platform) policies.
 */
export function effectivePolicySql(
  ctx: BlockSqlContext,
  options: {
    readonly tenantPolicies: boolean;
    readonly platformPolicies: boolean;
    readonly blockFiled?: readonly string[];
  },
): string {
  const fn = (name: string): string => ctx.fn(name);
  const signature = `${fn("approval_effective_policy")}(${ctx.idType}, text, text, jsonb)`;
  const blockFiled = options.blockFiled ?? [];

  if (!options.tenantPolicies) {
    return `
-- The policy a request snapshots: options.policies, as tenant policies are off.
create or replace function ${fn("approval_effective_policy")}(tenant ${ctx.idType}, subject_type text, action text, subject jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${fn("approval_policy")}(approval_effective_policy.subject_type, approval_effective_policy.action)
$$;
revoke execute on function ${signature} from public, anon, authenticated;`;
  }

  const p = (column: string): string => ctx.col("policies", column);
  const has = (column: string): boolean => ctx.has("policies", column);
  const platform = options.platformPolicies;
  const payload = approvalConditions(ctx) === "payload";

  const rules =
    !payload && ctx.installed("automations")
      ? ctx.of("automations")
      : undefined;

  const conditions = has("conditions")
    ? payload
      ? `
    if v_row.${p("conditions")} is not null
      and not ${fn("approval_condition")}(v_row.${p("conditions")}, coalesce(approval_effective_policy.subject, '{}'::jsonb)) then
      continue;
    end if;`
      : rules === undefined
        ? `
    if v_row.${p("conditions")} is not null then
      continue;
    end if;`
        : `
    if v_row.${p("conditions")} is not null then
      if v_fields is null then
        v_fields := ${rules.fn("rule_field_map")}(approval_effective_policy.subject_type);
      end if;
      if not ${rules.fn("rule_matches")}(v_row.${p("conditions")}, coalesce(approval_effective_policy.subject, '{}'::jsonb), v_fields, 'UTC', now()) then
        continue;
      end if;
    end if;`
    : "";

  const hasBlockFiled = blockFiled.length > 0;

  const blockSubjects = blockFiled
    .map((subject) => sqlString(subject))
    .join(", ");

  const missingFloor = platform
    ? `
    v_floor := '{"steps": [], "selfApproval": true, "expiresIn": null, "run": null}'::jsonb;
    v_matched := false;`
    : hasBlockFiled
      ? `
    if not v_block_subject then
      return null;
    end if;
    v_floor := '{"steps": [], "selfApproval": true, "expiresIn": null, "run": null}'::jsonb;
    v_matched := false;`
      : `
    return null;`;

  return `
-- The policy a request snapshots: the options.policies floor, tightened by
-- every enabled tenant policy whose conditions match the request payload.
-- A policy matches its subject type and action, \`*\` for any, and the
-- floor's effects when it names one. Steps add up, the stricter mode wins,
-- self-approval needs every policy to allow it and the shortest expiry
-- applies.${platform ? "\n-- Platform policies (no tenant) come first and stand in for a missing floor." : ""}
create or replace function ${fn("approval_effective_policy")}(tenant ${ctx.idType}, subject_type text, action text, subject jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_floor jsonb := ${fn("approval_policy")}(approval_effective_policy.subject_type, approval_effective_policy.action);
  v_row ${ctx.table("policies")}%rowtype;
  v_steps jsonb;
  v_level integer;
  v_self boolean;
  v_expires interval;
  v_ids jsonb := '[]'::jsonb;
  v_fields jsonb;
  v_effects jsonb;
  v_matched boolean := true;${hasBlockFiled ? `\n  v_block_subject boolean := approval_effective_policy.subject_type in (${blockSubjects});` : ""}
begin
  if v_floor is null then${missingFloor}
  end if;
  v_effects := coalesce(v_floor -> 'effects', '[]'::jsonb);
  v_steps := coalesce(v_floor -> 'steps', '[]'::jsonb);
  v_level := ${level("coalesce(v_floor ->> 'mode', 'authorize')", "v_steps")};
  v_self := coalesce((v_floor ->> 'selfApproval')::boolean, false);
  v_expires := (v_floor ->> 'expiresIn')::interval;
  for v_row in
    select * from ${ctx.table("policies")} x
    where (x.${p("tenant")} = approval_effective_policy.tenant${platform ? ` or x.${p("tenant")} is null` : ""})
      and (x.${p("subjectType")} = approval_effective_policy.subject_type or x.${p("subjectType")} = '*')
      and (x.${p("action")} = approval_effective_policy.action or x.${p("action")} = '*')${
        has("effect")
          ? `
      and (x.${p("effect")} is null or v_effects ? x.${p("effect")})`
          : ""
      }
      and x.${p("enabled")}
    order by ${platform ? `x.${p("tenant")} is null desc, ` : ""}x.${p("createdAt")}, x.${p("id")}
  loop${
    platform
      ? `
    if not v_matched ${hasBlockFiled ? "and not v_block_subject " : ""}and v_row.${p("tenant")} is not null then
      continue;
    end if;`
      : ""
  }${conditions}
    v_matched := true;
    v_steps := v_steps || v_row.${p("steps")};
    v_level := greatest(v_level, ${level(`v_row.${p("mode")}::text`, `v_row.${p("steps")}`)});
    v_self := v_self and v_row.${p("selfApproval")};${
      has("expiresIn")
        ? `
    v_expires := least(v_expires, v_row.${p("expiresIn")});`
        : ""
    }
    v_ids := v_ids || to_jsonb(v_row.${p("id")});
  end loop;
  if not v_matched then
    return null;
  end if;
  return jsonb_build_object(
    'steps', v_steps, 'selfApproval', v_self, 'expiresIn', v_expires::text, 'run', v_floor -> 'run',
    'mode', case when v_level = 1 then 'confirm' else 'authorize' end, 'policies', v_ids
  ) || case when jsonb_array_length(v_effects) > 0 then jsonb_build_object('effects', v_effects) else '{}'::jsonb end;
end;
$$;
revoke execute on function ${signature} from public, anon, authenticated;${payload ? approvalConditionSql(ctx) : ""}`;
}
