import type { BlockSqlContext } from "../context.ts";
import type {
  BlockSqlAccessProvider,
  BlockSqlLayout,
} from "../module-types.ts";

import { fillTemplate } from "../../core/access-sql.ts";
import { supportPermissionOpen, supportTenantMatch } from "../actor-guard.ts";
import { membershipSuspended } from "../shared.ts";
import { signInMatch } from "./mfa-sign-in-policy.ts";

/** The authorization provider the `provider` model needs, its id type checked. */
export function providerOf(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): BlockSqlAccessProvider {
  const provider = layout.accessProvider;

  if (!provider) {
    throw new TypeError(
      "blocks.permissions.model 'provider' needs an authorization provider: set authorization in better-supabase.config.ts.",
    );
  }

  if (provider.idType !== ctx.idType) {
    throw new TypeError(
      `blocks.permissions: the authorization provider (${provider.name}) gives scope "${provider.scope}" the type ${provider.idType}, but the access module renders ${ctx.idType} ids. Set blocks.permissions.idType to "${provider.idType}".`,
    );
  }

  return provider;
}

/** A provider template with `{scope}` and `values` filled. */
export function providerSql(
  provider: BlockSqlAccessProvider,
  name: keyof BlockSqlAccessProvider["functions"],
  values: Readonly<Record<string, string>>,
): string {
  const template = provider.functions[name];

  if (template === undefined) {
    throw new TypeError(`authorization.functions.${name} is not set`);
  }

  return fillTemplate(`authorization.functions.${name}`, template, {
    scope: provider.scope,
    ...values,
  });
}

export function notSuspended(
  ctx: BlockSqlContext,
  tenant: string,
  user: string,
): string {
  const suspended = membershipSuspended(ctx, tenant, user);

  return suspended === undefined ? "" : `\n    and not ${suspended}`;
}

/** The caller and tenant gates on a provider's direct grants. */
export function providerTenantFilter(
  ctx: BlockSqlContext,
  permission: string,
  tenant: string,
  typedTenant: string = tenant,
): string {
  return `better_supabase.cap_allows(${permission})
    and ${supportPermissionOpen(permission)}
    and not better_supabase.user_disabled(auth.uid())
    and not better_supabase.tenant_disabled(${typedTenant})
    and ${supportTenantMatch(tenant)}${signInMatch(ctx, typedTenant)}
    ${notSuspended(ctx, typedTenant, "auth.uid()")}`;
}
