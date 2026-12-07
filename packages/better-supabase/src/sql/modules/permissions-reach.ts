/** What `canReachSql` renders `can_reach` from. */
export interface CanReachInput {
  /** The tenant id type. */
  readonly id: string;
  /** The tenant scope's name, as a SQL string literal. */
  readonly scope: string;
  /**
   * The provider's `idsReaching` set, filled for `can_reach.permission`, or
   * `undefined` when `can_reach` answers as `can`.
   */
  readonly reaching: string | undefined;
  /** The membership suspension check, `""` without one. */
  readonly suspended: string;
}

/**
 * `can_reach(scope, scope_id, permission)`: `can`, or for the tenant scope
 * under a provider with `functions.idsReaching`, whether the caller could hold
 * the permission on some row of the tenant (through a share, a relation or a
 * row condition). The api-keys module checks a key's scopes with it.
 */
export function canReachSql(input: CanReachInput): string {
  const can =
    "better_supabase.can(can_reach.scope, can_reach.scope_id, can_reach.permission)";

  const body =
    input.reaching === undefined
      ? `  select ${can}`
      : `  select ${can}
    or (can_reach.scope in (${input.scope}, 'tenant')
      and not better_supabase.user_disabled(auth.uid())
      and not better_supabase.tenant_disabled(can_reach.scope_id)${input.suspended}
      and better_supabase.cap_allows(can_reach.permission)
      and can_reach.scope_id::text in (select t.id::text from ${input.reaching} as t(id)))`;

  return `-- can() for minting: whether the caller could hold the permission on some
-- row, through a share or a row condition as well as a role. The api-keys
-- module refuses a key scope the creator can't reach.
create or replace function better_supabase.can_reach(scope text, scope_id ${input.id}, permission text)
returns boolean
language sql
stable
security definer
cost 1000
set search_path = ''
as $$
${body}
$$;`;
}
