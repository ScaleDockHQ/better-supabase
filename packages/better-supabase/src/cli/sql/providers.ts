import type { ResolvedConfig } from "../../config/index.ts";
import type {
  BlockSqlAccessProvider,
  BlockSqlLayout,
  BlockSqlEntitlementsProvider,
} from "../../sql/index.ts";
import type { SqlFlags } from "./args.ts";

import { FormerPermissionKeyError } from "../../config/index.ts";
import {
  moduleLayout,
  modulePermissionKeys,
  resolveBlocks,
} from "../../sql/index.ts";
import {
  accessProviderMode,
  entitlementsMode,
  catalogKeyProblems,
  moduleKeyProblems,
  providerKeyUses,
} from "../authorization.ts";
import { CliError } from "../core/errors.ts";
import { compiledReadSets } from "../read-sets.ts";
import { moduleLayoutFor, schemasDirOf } from "../sql-layout.ts";

/** Modules that fill the `memberships` claim, which a provider's hook may own. */
export const MEMBERSHIP_CLAIM_MODULES: ReadonlySet<string> = new Set([
  "memberships",
]);

/**
 * Whether the provider's access token hook writes the `memberships` claim
 * itself.
 */
export const providerOwnsMemberships = (config: ResolvedConfig): boolean =>
  config.authorization?.tokenHook?.ownedClaims.includes("memberships") ?? false;

/**
 * The provider's memberships for the `entitlements` module. When `names`
 * resolve to that module, an invalid mode (no provider, a scope it lacks, an
 * unknown id type) throws instead of falling back to the tenant module. Without
 * `names` (`blocks list --installed`) it only describes the modules, so it
 * doesn't.
 */
function entitlementsProviderFor(
  config: ResolvedConfig,
  names?: readonly string[],
): BlockSqlEntitlementsProvider | undefined {
  const mode = entitlementsMode(config);

  switch (mode.kind) {
    case "tenant": {
      return undefined;
    }

    case "provider": {
      return mode.provider;
    }

    case "invalid": {
      if (
        names === undefined ||
        !resolveBlocks(names, {}).some(
          (module) => module.name === "entitlements",
        )
      ) {
        return undefined;
      }

      throw new TypeError(mode.problem);
    }

    default: {
      const unreachable: never = mode;

      return unreachable;
    }
  }
}

/**
 * The provider for the `access` module's `provider` model. When `names` resolve
 * to `access`, an invalid mode throws, and so does a module permission key the
 * provider doesn't mark `sqlComplete: true`. `blocks list --installed` (no
 * `names`) doesn't render, so it doesn't throw.
 */
function accessProviderFor(
  config: ResolvedConfig,
  names?: readonly string[],
): BlockSqlAccessProvider | undefined {
  const mode = accessProviderMode(config);

  const renders =
    names !== undefined &&
    resolveBlocks(names, {}).some((module) => module.name === "permissions");

  switch (mode.kind) {
    case "off": {
      return undefined;
    }

    case "provider": {
      if (!renders || !config.authorization) {
        return mode.access;
      }

      let keys: ReturnType<typeof modulePermissionKeys>;

      try {
        keys = modulePermissionKeys(
          config.blocks,
          names,
          config.subjects,
          config.authorization.actionKeys,
        );
      } catch (error) {
        if (error instanceof FormerPermissionKeyError) {
          throw new CliError("config_invalid", error.message, { cause: error });
        }

        throw error;
      }

      const problems = [
        ...moduleKeyProblems(config.authorization, keys),
        ...catalogKeyProblems(
          config.authorization,
          providerKeyUses(config.authorization),
        ),
      ];

      if (problems.length > 0) {
        throw new TypeError(
          problems.map((problem) => problem.message).join("\n"),
        );
      }

      return mode.access;
    }

    case "invalid": {
      if (!renders) {
        return undefined;
      }

      throw new TypeError(mode.problem);
    }

    default: {
      const unreachable: never = mode;

      return unreachable;
    }
  }
}

/** The provider's permission keys, for `api-keys` scopes. */
const permissionKeysFor = (
  config: ResolvedConfig,
): readonly string[] | undefined =>
  config.authorization?.permissions?.map((permission) => permission.key);

export async function layout(
  config: ResolvedConfig,
  args: SqlFlags,
  names?: readonly string[],
): Promise<BlockSqlLayout> {
  return {
    ...moduleLayout(
      config,
      args["tests-dir"],
      [],
      entitlementsProviderFor(config, names),
      accessProviderFor(config, names),
      permissionKeysFor(config),
    ),
    schemasDir: await schemasDirOf(config),
  };
}

/**
 * The layout, with `config.readSets` compiled when `names` includes
 * `read-sets`. `readSetsFrom: false` leaves them out, for a caller that runs
 * before the generated client they import exists.
 */
export async function layoutFor(
  config: ResolvedConfig,
  args: SqlFlags,
  names: readonly string[],
  readSetsFrom: ResolvedConfig | false = config,
): Promise<BlockSqlLayout> {
  const entitlementsProvider = entitlementsProviderFor(config, names);

  const resolved = new Set(
    resolveBlocks(
      names,
      entitlementsProvider ? { entitlementsProvider } : {},
    ).map((module) => module.name),
  );

  const accessProvider = accessProviderFor(config, names);

  return moduleLayoutFor(config, {
    names,
    testsDir: args["tests-dir"],
    readSets:
      readSetsFrom !== false && resolved.has("read-sets")
        ? await compiledReadSets(readSetsFrom)
        : [],
    ...(entitlementsProvider ? { entitlementsProvider } : {}),
    ...(accessProvider ? { accessProvider } : {}),
    permissionCatalog: permissionKeysFor(config),
  });
}
