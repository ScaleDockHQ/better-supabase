import type { AccessBlockConfig, AnyBlocksConfig } from "../config/blocks.ts";
import type { SubjectsConfig } from "../config/types/subjects.ts";
import type {
  BlockSqlContext,
  BlockSqlContextSource,
  BlockSqlIdType,
  Contributor,
} from "./context.ts";
import type { BlockContributions } from "./contributions.ts";
import type { BlockSqlLayout, BlockSql } from "./module-types.ts";
import type { RedundantNull, ViewColumns } from "./view-columns.ts";

import { installedBlockSubjects } from "../config/block-subjects.ts";
import { approverForNamesRequest } from "../core/access-sql.ts";
import { createModuleContext } from "./context.ts";
import { providerAnswersForGuests } from "./guest-sql.ts";
import { renamedInstances, rendersOwnInstance } from "./instance-names.ts";
import { redundantTableNulls, viewColumns } from "./view-columns.ts";

/** The registry `moduleContext` reads names and integrations from. */
export interface BlockSqlRegistry {
  readonly modules: Readonly<Record<string, BlockSql>>;
  readonly resolve: (
    names: readonly string[],
    layout: BlockSqlLayout,
  ) => readonly BlockSql[];
}

let bound: BlockSqlRegistry | undefined;

/**
 * Called once by `registry.ts`. The registry imports every module, and some
 * modules build their SQL from a context, so the context reads the registry
 * through this binding instead of importing it.
 */
export function bindModuleRegistry(registry: BlockSqlRegistry): void {
  bound = registry;
}

function registry(): BlockSqlRegistry {
  if (!bound) {
    throw new Error("The SQL module registry is not loaded.");
  }

  return bound;
}

/**
 * The registered SQL module `name`, for a module that reads others'
 * declarations.
 */
export function registeredModule(name: string): BlockSql | undefined {
  return registry().modules[name];
}

/**
 * The context a module renders with for `layout`; with `instance`, the context
 * of that instance of the module.
 */
export function moduleContext(
  name: string,
  layout: BlockSqlLayout = {},
  installed?: readonly string[],
  instance?: string,
): BlockSqlContext {
  return createModuleContext(
    name,
    (module) => registry().modules[module]?.names,
    moduleContextSource(name, layout, installed, instance),
  );
}

/**
 * The context source `moduleContext` builds from `layout`, for a caller that
 * looks names up itself (an upgrade step reads a table by its old name).
 */
/**
 * `subjects` with `auditReads` off on the record types whose table the
 * provider's `readLogged` lists: its function already writes the audit row, so
 * `record_subject_read` would log the read twice.
 */
function withoutProviderLoggedReads(
  subjects: SubjectsConfig,
  logged: readonly string[] | undefined,
): SubjectsConfig {
  if (logged === undefined || logged.length === 0) {
    return subjects;
  }

  const qualify = (table: string): string =>
    table.includes(".") ? table : `public.${table}`;

  const tables = new Set(logged.map(qualify));

  return Object.fromEntries(
    Object.entries(subjects).map(([type, entry]) => [
      type,
      entry.auditReads === true &&
      typeof entry.table === "string" &&
      tables.has(qualify(entry.table))
        ? { ...entry, auditReads: false }
        : entry,
    ]),
  );
}

export function moduleContextSource(
  name: string,
  layout: BlockSqlLayout = {},
  installed?: readonly string[],
  instance?: string,
): BlockSqlContextSource {
  const modules = withProviderDefaults(layout);
  const readable = new Map<string, ReadonlySet<string>>();

  return {
    ...(modules ? { modules } : {}),
    ...(layout.claims ? { claims: layout.claims } : {}),
    ...(layout.subjects
      ? {
          subjects: withoutProviderLoggedReads(
            installed
              ? installedBlockSubjects(
                  layout.subjects,
                  installed,
                  layout.modules ?? {},
                )
              : layout.subjects,
            layout.accessProvider?.readLogged,
          ),
        }
      : {}),
    ...(layout.appTables ? { appTables: Object.keys(layout.appTables) } : {}),
    ...(layout.ownTables ? { ownTables: layout.ownTables } : {}),
    ...(layout.permissionCatalog
      ? { permissionCatalog: layout.permissionCatalog }
      : {}),
    ...(layout.providerActionKeys?.blocks
      ? { providerActionKeys: layout.providerActionKeys.blocks }
      : {}),
    ...providerPeople(modules, layout),
    ...(layout.foreignKeys ? { foreignKeys: layout.foreignKeys } : {}),
    ...(layout.declaredColumns
      ? { declaredColumns: layout.declaredColumns }
      : {}),
    ...(layout.idTypes ? { idTypes: layout.idTypes } : {}),
    ...(layout.providerApprovals
      ? { providerApprovals: layout.providerApprovals }
      : {}),
    ...(layout.rerunnable === true ? { rerunnable: true } : {}),
    ...(layout.grants
      ? {
          exposed: layout.grants.map(({ table }) =>
            table.includes(".") ? table : `public.${table}`,
          ),
        }
      : {}),
    ...(layout.accessProvider?.wildcards
      ? { permissionWildcards: layout.accessProvider.wildcards }
      : {}),
    ...(layout.accessProvider?.fieldWrites
      ? { providerFieldWrites: layout.accessProvider.fieldWrites }
      : {}),
    ...(layout.accessProvider?.fieldViews
      ? { providerFieldViews: layout.accessProvider.fieldViews }
      : {}),
    ...(layout.accessProvider?.functions.tenantsWithPlan === undefined
      ? {}
      : {
          providerTenantsWithPlan:
            layout.accessProvider.functions.tenantsWithPlan,
          providerScope: layout.accessProvider.scope,
        }),
    ...(layout.ownViews ? { ownViews: layout.ownViews } : {}),
    ...(layout.appColumns ? { appColumns: layout.appColumns } : {}),
    ...(layout.appFunctions ? { appFunctions: layout.appFunctions } : {}),
    ...(layout.ownColumns && layout.keepUndeclaredColumns !== true
      ? { ownColumns: layout.ownColumns }
      : {}),
    ...(installed ? { installed } : {}),
    ...(layout.instances ? { instances: layout.instances } : {}),
    ...(instance === undefined || instance === name ? {} : { instance }),
    contributors: (block) => contributorsOf(block, layout, installed),
    ...(layout.scope ? { scope: layout.scope } : {}),
    ...(layout.blockTenantColumn
      ? { tenantColumn: layout.blockTenantColumn }
      : {}),
    ...(layout.blockBrand ? { brand: layout.blockBrand } : {}),
    ...providerIdType(layout),
    ...providerGuests(layout),
    ...(modules?.permissions?.model === "provider" &&
    (layout.accessProvider?.functions.idsWithFor === undefined ||
      layout.accessProvider.functions.isPlatformFor === undefined)
      ? { providerCallerOnly: true }
      : {}),
    ...(modules?.permissions?.model === "provider" &&
    layout.accessProvider?.functions.rowsWith !== undefined
      ? {
          providerRowsWith: layout.accessProvider.functions.rowsWith,
          ...(layout.accessProvider.functions.rowsWithFor === undefined
            ? {}
            : {
                providerRowsWithFor:
                  layout.accessProvider.functions.rowsWithFor,
              }),
        }
      : {}),
    ...(modules?.permissions?.model === "provider" &&
    layout.accessProvider?.functions.roleOn !== undefined
      ? { providerRoleOn: layout.accessProvider.functions.roleOn }
      : {}),
    integrations(module) {
      const definition = registry().modules[module];

      if (!definition || definition.integrates?.includes("*")) {
        return;
      }

      let set = readable.get(module);

      if (!set) {
        set = new Set([
          ...registry()
            .resolve([module], layout)
            .map((entry) => entry.name),
          ...(definition.integrates ?? []),
        ]);
        readable.set(module, set);
      }

      return set;
    },
  };
}

/**
 * One fact, in the order every block default follows: the config entry, then
 * the authorization provider's value, then the fallback.
 */
function resolveFact<T>(
  configured: T | undefined,
  provided: T | undefined,
  fallback?: T,
): T | undefined {
  return configured ?? provided ?? fallback;
}

/**
 * The modules that install their functions in `better_supabase` whatever
 * `schema` says.
 */

/**
 * `blocks` with what the authorization provider already says: a `memberships`
 * block over the app's membership table, whose role the provider reads through
 * a roles table, gets the same `roleThrough`, unless the config sets one.
 */
function withProviderDefaults(
  layout: BlockSqlLayout,
): AnyBlocksConfig | undefined {
  return viewColumnsOf(layout).modules;
}

/**
 * The `null` entries a render refuses for the layout's views, and those that
 * restate an optional column the app's table lacks.
 */
export function redundantNulls(
  layout: BlockSqlLayout,
): readonly RedundantNull[] {
  return [
    ...viewColumnsOf(layout, true).redundant,
    ...redundantTableNulls(
      layout,
      layout.modules,
      (module) => registry().modules[module]?.names,
    ),
  ];
}

/**
 * The provider defaults, then the optional columns the app's views lack mapped
 * to `null`, with the required columns they lack.
 */
export function viewColumnsOf(
  layout: BlockSqlLayout,
  collect = false,
): ViewColumns {
  const found = viewColumnsFrom(layout);
  const [first] = found.redundant;

  if (first !== undefined && !collect) {
    throw new TypeError(
      `blocks.${first.block}.columns.${first.logical}.${first.column}: maps to null, but ${first.view} has no "${first.name}" column, so the block leaves it out already. Remove the entry.`,
    );
  }

  return found;
}

/**
 * The view columns of each layout object. A tracked render hands every call the
 * same layout proxy, which already recorded the reads of the first call, and
 * another render gets another proxy, so a cached render sees each read.
 */
const viewColumnsByLayout = new WeakMap<BlockSqlLayout, ViewColumns>();

function viewColumnsFrom(layout: BlockSqlLayout): ViewColumns {
  const held = viewColumnsByLayout.get(layout);

  if (held !== undefined) {
    return held;
  }

  const found = viewColumnsOfLayout(layout);
  viewColumnsByLayout.set(layout, found);

  return found;
}

function viewColumnsOfLayout(layout: BlockSqlLayout): ViewColumns {
  return viewColumns(
    layout,
    withProviderClaimsHook(
      layout,
      withProviderPlatformRoles(
        layout,
        withProviderDisabledAt(
          layout,
          withProviderRoles(layout, withProviderSuspension(layout)),
        ),
      ),
    ),
    (module) => registry().modules[module]?.names,
  );
}

/**
 * `blocks.permissions.disabled` from the provider's `suspension` under the
 * `provider` model, per subject, unless the config sets that subject.
 */
function withProviderSuspension(
  layout: BlockSqlLayout,
): AnyBlocksConfig | undefined {
  const modules = layout.modules;
  const suspension = layout.accessProvider?.suspension;
  const access = modules?.permissions;

  if (!modules || !suspension || access?.model !== "provider") {
    return modules;
  }

  const configured = access.disabled ?? {};

  const useProviderUser =
    configured.user === undefined && suspension.user !== undefined;

  const tenant = resolveFact(configured.tenant, suspension.tenant);

  const userKey = resolveFact(
    configured.userKey,
    useProviderUser ? suspension.userKey : undefined,
  );

  const disabled: NonNullable<AccessBlockConfig["disabled"]> = {
    ...configured,
    ...(tenant === undefined ? {} : { tenant }),
    ...(useProviderUser ? { user: suspension.user } : {}),
    ...(userKey === undefined ? {} : { userKey }),
  };

  if (
    disabled.tenant === configured.tenant &&
    disabled.user === configured.user &&
    disabled.userKey === configured.userKey
  ) {
    return modules;
  }

  return { ...modules, permissions: { ...access, disabled } };
}

/**
 * `blocks.memberships.columns.memberships.disabledAt` from the provider's
 * membership table, unless the config maps it.
 */
function withProviderDisabledAt(
  layout: BlockSqlLayout,
  modules: AnyBlocksConfig | undefined,
): AnyBlocksConfig | undefined {
  const members = layout.accessProvider?.memberships;
  const tenant = modules?.["memberships"];

  if (
    !modules ||
    !members ||
    tenant === undefined ||
    tenant.mode === "custom" ||
    tenant.columns?.["memberships"]?.["disabledAt"] !== undefined
  ) {
    return modules;
  }

  const mapped = tenant.tables?.["memberships"];

  if (typeof mapped !== "string") {
    return modules;
  }

  const table = mapped.includes(".")
    ? mapped
    : `${tenant.schema ?? "better_supabase"}.${mapped}`;

  const disabledAt = members.find((entry) => entry.table === table)?.disabledAt;

  if (disabledAt === undefined || layout.ownTables?.[table] === undefined) {
    return modules;
  }

  return {
    ...modules,
    memberships: {
      ...tenant,
      columns: {
        ...tenant.columns,
        memberships: { ...tenant.columns?.["memberships"], disabledAt },
      },
    },
  };
}

/**
 * `blocks.impersonation.options.claimsHook` from the provider's `tokenHook`
 * function, unless the config sets one.
 */
function withProviderClaimsHook(
  layout: BlockSqlLayout,
  modules: AnyBlocksConfig | undefined,
): AnyBlocksConfig | undefined {
  const hook = layout.accessProvider?.tokenHook?.function;
  const impersonation = modules?.["impersonation"];

  if (
    !modules ||
    hook === undefined ||
    impersonation === undefined ||
    impersonation.mode === "custom" ||
    impersonation.options?.["claimsHook"] !== undefined
  ) {
    return modules;
  }

  return {
    ...modules,
    impersonation: {
      ...impersonation,
      options: {
        ...impersonation.options,
        claimsHook: resolveFact(undefined, hook),
      },
    },
  };
}

/**
 * `blocks.invitations.options.platformRoles` from the provider's
 * `platformRoles` under the `provider` model, unless the config sets it.
 */
function withProviderPlatformRoles(
  layout: BlockSqlLayout,
  modules: AnyBlocksConfig | undefined,
): AnyBlocksConfig | undefined {
  const platform = layout.accessProvider?.platformRoles;
  const invitations = modules?.["invitations"];

  if (
    !modules ||
    !platform ||
    modules.permissions?.model !== "provider" ||
    invitations === undefined ||
    invitations.mode === "custom" ||
    invitations.options?.["platformRoles"] !== undefined
  ) {
    return modules;
  }

  return {
    ...modules,
    invitations: {
      ...invitations,
      options: {
        ...invitations.options,
        platformRoles: resolveFact(
          invitations.options?.["platformRoles"],
          platform,
        ),
      },
    },
  };
}

function withProviderRoles(
  layout: BlockSqlLayout,
  modules: AnyBlocksConfig | undefined,
): AnyBlocksConfig | undefined {
  const sources = layout.accessProvider?.roleSources;
  const tenant = modules?.["memberships"];

  if (
    !modules ||
    !sources ||
    tenant === undefined ||
    tenant.mode === "custom" ||
    tenant.options?.["roleThrough"] !== undefined
  ) {
    return modules;
  }

  const mapped = tenant.tables?.["memberships"];

  if (typeof mapped !== "string") {
    return modules;
  }

  const table = mapped.includes(".")
    ? mapped
    : `${tenant.schema ?? "better_supabase"}.${mapped}`;

  if (layout.ownTables?.[table] === undefined) {
    return modules;
  }

  const role = tenant.columns?.["memberships"]?.["role"] ?? "role";

  const source = sources.find(
    (entry) => entry.table === table && entry.role.column === role,
  );

  if (!source) {
    return modules;
  }

  return {
    ...modules,
    memberships: {
      ...tenant,
      options: { ...tenant.options, roleThrough: source.role.through },
    },
  };
}

/**
 * The provider's `approverFor` (when it names the request with `{id}`,
 * `{requester}` or `{tenant}`) and `managedUsers` templates, which only count
 * under the `provider` model.
 */
function providerPeople(
  modules: AnyBlocksConfig | undefined,
  layout: BlockSqlLayout,
): { providerApproverFor?: string; providerManagedUsers?: string } {
  const functions = layout.accessProvider?.functions;

  if (modules?.permissions?.model !== "provider" || functions === undefined) {
    return {};
  }

  return {
    ...(functions.approverFor !== undefined &&
    approverForNamesRequest(functions.approverFor)
      ? { providerApproverFor: functions.approverFor }
      : {}),
    ...(functions.managedUsers === undefined
      ? {}
      : { providerManagedUsers: functions.managedUsers }),
  };
}

/**
 * The tenant id type the authorization provider gives, preferring the access
 * model's scope.
 */
function providerIdType(layout: BlockSqlLayout): {
  providerIdType?: BlockSqlIdType;
} {
  const idType =
    layout.accessProvider?.idType ?? layout.entitlementsProvider?.idType;

  return idType ? { providerIdType: idType } : {};
}

/**
 * Whether the authorization provider answers for guests, which only counts
 * under the `provider` model.
 */
function providerGuests(layout: BlockSqlLayout): { providerGuests?: boolean } {
  return providerAnswersForGuests(layout) ? { providerGuests: true } : {};
}

/**
 * The installed instances whose block contributes to `block`, in block order,
 * each with the instance of `block` its `uses` names.
 */
function contributorsOf<K extends keyof BlockContributions>(
  block: K,
  layout: BlockSqlLayout,
  installed: readonly string[] | undefined,
): readonly Contributor<K>[] {
  if (installed === undefined) {
    return [];
  }

  const set = new Set(installed);

  return Object.entries(registry().modules).flatMap(([name, definition]) => {
    const contribute = set.has(name)
      ? definition.contributes?.[block]
      : undefined;

    if (contribute === undefined) {
      return [];
    }

    return [
      ...(rendersOwnInstance(name, layout) ? [name] : []),
      ...renamedInstances(name, layout).map((each) => each.name),
    ].flatMap((instance): Contributor<K>[] => {
      const uses = layout.instances?.[instance]?.uses[block];

      // A renamed instance would repeat its block's subject types and action
      // names, so it contributes only where its `uses` sends it, or to the
      // default instance of a block its block requires.
      if (
        instance !== name &&
        uses === undefined &&
        !definition.requires.includes(block)
      ) {
        return [];
      }

      const own = moduleContext(name, layout, installed, instance);

      return own.mode === "custom"
        ? []
        : [
            {
              instance: uses ?? block,
              contribute: (target) => contribute(own, target),
            },
          ];
    });
  });
}
