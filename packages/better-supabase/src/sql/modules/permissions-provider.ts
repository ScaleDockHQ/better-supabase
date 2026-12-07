import type { BlockSqlContext } from "../context.ts";
import type {
  BlockSqlAccessProvider,
  BlockSqlLayout,
} from "../module-types.ts";

import { fillTemplate } from "../../core/access-sql.ts";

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
