import type {
  ActiveTenantSource,
  AuthorizationProvider,
  DisabledRow,
  ResolvedConfig,
} from "../../config/index.ts";
import type { BlockSqlEntitlementsProvider } from "../../sql/index.ts";
import type { ProviderRequirement } from "../authorization.ts";
import type { ProviderCall } from "./provider-calls.ts";
import type { DoctorContext, FindingInput, Rule, TextFile } from "./rules.ts";

import {
  DEFAULT_ACTIVE_TENANT,
  FormerPermissionKeyError,
  restatedEntries,
} from "../../config/index.ts";
import {
  listActions,
  modulePermissionKeys,
  redundantNulls,
  sameTemplateFunction,
  SQL_MODULES,
  clientNotNull,
  templatePlaceholderProblems,
} from "../../sql/index.ts";
import {
  accessRequirements,
  entitlementRequirements,
  entitlementsMode,
  catalogKeyProblems,
  moduleKeyProblems,
  providerKeyUses,
  providerLabel,
  unsafeKey,
} from "../authorization.ts";
import { mergeRestated, probeRestated } from "../restated-probe.ts";
import { accessModule, adoptionContext, appViewsOf } from "./app-tables.ts";
import { functionShares } from "./function-shares.ts";
import { providerCalls } from "./provider-calls.ts";
import { withoutStrings } from "./rls.ts";
import { catalogOf, policyObject, qualified } from "./shared.ts";
import { shareConflicts, tableShares } from "./table-shares.ts";

const TEMPLATE_EFFECT: Readonly<
  Partial<Record<keyof AuthorizationProvider["functions"], string>>
> = {
  memberIds:
    "their membership checks read the tenant module's memberships table instead of the provider",
  idsWithFor:
    "their checks of another user's tenant permissions (can_user, member_can) raise 0A000 (ACCESS_CALLER_ONLY) or are skipped",
  isPlatformFor:
    "their checks of another user's platform permissions (platform_can) answer false or are skipped",
  canAssignFor:
    "better_supabase.can_assign_as is not written and the inviter's right to assign the role is not checked again when the invitation is accepted",
};

function describeDisabledForm(
  owner: string,
  key: "user" | "tenant",
  form: string | DisabledRow,
): string {
  if (typeof form === "string") {
    const table = form.split(".").slice(0, -1).join(".");

    return `${owner} uses the column form "${form}": it disables a ${key} only when that column is set, so a ${key} with no row in ${table} gets through.`;
  }

  return `${owner} uses the row form on ${form.table}: it needs an active row, so a ${key} with no row there is disabled.`;
}

function activeTenantLabel(source: ActiveTenantSource): string {
  if (source === "claim") {
    return "the app_metadata claim";
  }

  if (source === "resolver") {
    return "the request (the tenant resolver)";
  }

  return `the profile column ${source.profileColumn}`;
}

/** The optional templates installed modules call that the provider doesn't set. */
function missingTemplates(
  context: DoctorContext,
  provider: AuthorizationProvider,
): FindingInput[] {
  const installed = new Set(context.config.blockNames);
  const callers = new Map<keyof AuthorizationProvider["functions"], string[]>();

  for (const module of Object.values(SQL_MODULES)) {
    if (!installed.has(module.name)) {
      continue;
    }

    for (const name of module.providerFunctions ?? []) {
      if (provider.functions[name] !== undefined) {
        continue;
      }

      if (
        name === "canAssignFor" &&
        context.config.blocks.permissions?.functions?.canAssignFor
      ) {
        continue;
      }

      callers.set(name, [...(callers.get(name) ?? []), module.name]);
    }
  }

  const optional = new Map<
    keyof AuthorizationProvider["functions"],
    string[]
  >();

  for (const module of Object.values(SQL_MODULES)) {
    if (!installed.has(module.name)) {
      continue;
    }

    for (const [name, gain] of Object.entries(module.providerOptional ?? {})) {
      // SAFETY: `providerOptional` is keyed by the provider's template names.
      const template = name as keyof AuthorizationProvider["functions"];

      if (
        provider.functions[template] === undefined &&
        !(
          template === "approverFor" &&
          hasConfiguredDecider(context, module.name)
        )
      ) {
        optional.set(template, [
          ...(optional.get(template) ?? []),
          `${module.name} (${gain})`,
        ]);
      }
    }
  }

  const info = [...optional].map(([name, uses]): FindingInput => ({
    severity: "info",
    message: `${providerLabel(provider)} doesn't set authorization.functions.${name}, which the ${uses.join("; ")} would read. Set it to let the provider answer instead of repeating that in blocks config.`,
    target: `authorization.functions.${name}`,
  }));

  return [
    ...info,
    ...[...callers].map(([name, modules]): FindingInput => ({
      severity: "warning",
      message: `The ${modules.join(", ")} ${modules.length > 1 ? "modules call" : "module calls"} authorization.functions.${name}, which ${providerLabel(provider)} doesn't set, so under the provider model ${TEMPLATE_EFFECT[name] ?? "those calls fail"}. Use a provider that sets ${name}${name === "canAssignFor" ? ", or set blocks.permissions.functions.canAssignFor" : ""}.`,
      target: `authorization.functions.${name}`,
    })),
  ];
}

const hasConfiguredDecider = (
  context: DoctorContext,
  module: string,
): boolean =>
  typeof context.config.blocks[module]?.options?.["decider"] === "string";

/**
 * Tables whose generated policies call the provider's functions by role and
 * scope only.
 */
const SUPPORT_SESSION_APPROVAL = "support-session";

const POLICY_TABLES = new Set(["storage.objects", "realtime.messages"]);

const POLICY =
  /create\s+policy\s+("(?:[^"]|"")+"|[\w$]+)\s+on\s+((?:"[^"]+"|\w+)\s*\.\s*(?:"[^"]+"|\w+))([\s\S]*?);/gi;

const unquote = (name: string): string =>
  name.replaceAll(/^"|"$/g, "").replaceAll('""', '"');

interface ProviderPolicy {
  readonly name: string;
  readonly table: string;
  readonly calls: readonly ProviderCall[];
  readonly file: string;
  readonly line: number;
}

/**
 * Policies better-supabase generates (`bsb_` names) on `storage.objects` and
 * `realtime.messages` that call the provider's templates, with the keys they
 * pass. The first file that declares a policy wins, matching the `sqlFiles`
 * order (declarative schemas, then the newest migration).
 */
function providerPolicies(
  provider: AuthorizationProvider,
  files: readonly TextFile[],
): ProviderPolicy[] {
  const seen = new Set<string>();
  const found: ProviderPolicy[] = [];

  for (const file of files) {
    for (const match of file.text.matchAll(POLICY)) {
      const name = unquote(match[1]!);

      const table = match[2]!
        .split(".")
        .map((part) => unquote(part.trim()))
        .join(".");

      if (!POLICY_TABLES.has(table) || !/^bsb?_/.test(name)) {
        continue;
      }

      const id = `${table}.${name}`;

      if (seen.has(id)) {
        continue;
      }

      seen.add(id);
      const calls = providerCalls(provider, match[3]!);

      if (calls.length === 0) {
        continue;
      }

      found.push({
        name,
        table,
        calls,
        file: file.path,
        line: file.text.slice(0, match.index).split("\n").length,
      });
    }
  }

  return found;
}

/**
 * `buckets` entries whose access policy reaches the provider's functions:
 * through `sql` templates, or through the access contract under the `provider`
 * model. Their keys and scope (the tenant scope for `tenant`).
 */
export function providerBucketKeys(
  config: Pick<ResolvedConfig, "buckets" | "authorization" | "blocks">,
): {
  readonly bucket: string;
  readonly keys: readonly string[];
  readonly scope: string;
}[] {
  const provider = config.authorization;

  if (!provider) {
    return [];
  }

  const providerModel = config.blocks.permissions?.model === "provider";

  return Object.entries(config.buckets).flatMap(([bucket, entry]) => {
    const policy = entry.policy;

    if (policy === undefined || typeof policy === "string") {
      return [];
    }

    if (policy.sql === undefined && !providerModel) {
      return [];
    }

    const scope = policy.scope ?? "tenant";

    return [
      {
        bucket,
        keys: [
          ...new Set(
            Object.values(policy.access).filter(
              (key): key is string => typeof key === "string",
            ),
          ),
        ],
        scope: scope === "tenant" ? provider.tenantScope : scope,
      },
    ];
  });
}

/**
 * Why a policy's scope can't work with the provider: a scope it doesn't
 * declare, or a key it grants only at other scopes.
 */
function placementProblems(
  provider: AuthorizationProvider,
  call: ProviderCall,
  where: string,
): string[] {
  if (call.scope === "platform") {
    return [];
  }

  const label = providerLabel(provider);

  if (!provider.scopes.some((scope) => scope.name === call.scope)) {
    return [
      `${where} uses scope "${call.scope}", which ${label} doesn't declare. Use one of ${provider.scopes.map((scope) => scope.name).join(", ") || "its scopes"}.`,
    ];
  }

  const declared = provider.permissions?.find(
    (permission) => permission.key === call.key,
  )?.scopes;

  if (!declared || declared.length === 0 || declared.includes(call.scope)) {
    return [];
  }

  return [
    `${where} checks "${call.key}" at scope "${call.scope}", but ${label} grants it at ${declared.map((scope) => `"${scope}"`).join(", ")}, so its SQL functions never grant it there. Use scope "${declared[0]}".`,
  ];
}

/**
 * The provider's memberships for the `entitlements` SQL module, when that mode
 * is valid.
 */
export function entitlementsModule(
  context: Pick<DoctorContext, "config">,
): BlockSqlEntitlementsProvider | undefined {
  const mode = entitlementsMode(context.config);

  return mode.kind === "provider" ? mode.provider : undefined;
}

/**
 * Checks a function a template calls against `authorization.requires` and the
 * database: listed, executable by `role`, and present when the snapshot read
 * its schema. `undefined` when it passes.
 */
function requirementProblem(
  context: DoctorContext,
  provider: AuthorizationProvider,
  requirement: Pick<ProviderRequirement, "function" | "role">,
  caller: string,
): { readonly message: string; readonly severity?: "info" } | undefined {
  const label = providerLabel(provider);

  const listed = (provider.requires ?? []).filter((entry) =>
    sameTemplateFunction(entry.function, requirement.function),
  );

  if (provider.requires !== undefined && listed.length === 0) {
    return {
      message: `${caller} calls ${requirement.function}, but ${label} doesn't list it in authorization.requires. Use a provider version that lists every function its templates call.`,
    };
  }

  if (
    listed.length > 0 &&
    !listed.some((entry) => entry.role === requirement.role)
  ) {
    return {
      message: `${label} says only ${listed.map((entry) => entry.role).join(", ")} may execute ${requirement.function}, but ${caller} calls it as ${requirement.role}. Grant it execute to ${requirement.role} through the provider.`,
    };
  }

  const schema = requirement.function.slice(
    0,
    requirement.function.indexOf("."),
  );

  if (!context.snapshot.schemas.includes(schema)) {
    return undefined;
  }

  const present = catalogOf(context).functions.some((fn) =>
    sameTemplateFunction(`${fn.schema}.${fn.name}`, requirement.function),
  );

  return present
    ? undefined
    : {
        message: `${requirement.function} is not in the database, but ${caller} calls it. Apply the provider's migration before the SQL modules.`,
      };
}

/** Doctor spends at most this long rendering blocks without a config entry. */
const PROBE_BUDGET_MS = 20_000;

/**
 * Config entries that equal their resolved default (BS427): identity column
 * mappings, `null`s for columns the views lack, empty maps, a tenant column
 * that repeats `sql.tenantColumn` and values equal to the provider's.
 */
async function restatedDefaults(
  context: DoctorContext,
): Promise<FindingInput[]> {
  const provider =
    context.config.authorization && accessModule(context).kind === "provider"
      ? context.config.authorization
      : undefined;

  const probed = await probeRestated(context.config, {
    budgetMs: PROBE_BUDGET_MS,
  }).catch(() => []);

  return mergeRestated(
    restatedEntries({
      blocks: context.config.blocks,
      sqlTenantColumn: context.config.sql.tenantColumn,
      subjects: context.config.subjects,
      restatedDefaults: context.config.restatedDefaults,
      shares: context.config.shares,
      genFunctions: context.config.functions,
      blockNotNull: (name) =>
        Object.entries(context.config.blocks).flatMap(([key, entry]) => {
          const declared = clientNotNull(entry?.block ?? key, name);

          return declared === undefined ? [] : [declared];
        })[0],
      provider,
      defaultColumns: (module) => SQL_MODULES[module]?.names?.tables,
      // Without a snapshot there are no views, so no `null` can be redundant.
      nulls: Reflect.has(context, "snapshot")
        ? redundantNulls({
            modules: context.config.blocks,
            ...appViewsOf(context),
            ...adoptionContext(context),
          })
        : [],
    }),
    probed,
  ).map((entry) => ({
    message: `${entry.path} ${entry.reason}. Remove it: the default is the same (\`better-supabase codemod config --prune\` removes it).`,
    target: entry.path,
  }));
}

/**
 * Counts the action keys the config writes that the provider's `actionKeys`
 * could supply, per kind, next to the keys it already supplies.
 */
function providerKeyCount(context: DoctorContext): FindingInput[] {
  const { config } = context;

  if (
    config.authorization === undefined ||
    accessModule(context).kind !== "provider"
  ) {
    return [];
  }

  const actions = listActions(config);
  const written = actions.filter((entry) => entry.source === "config");

  if (written.length === 0) {
    return [];
  }

  const byKind = new Map<string, number>();

  for (const entry of written) {
    byKind.set(entry.kind, (byKind.get(entry.kind) ?? 0) + 1);
  }

  const supplied = actions.filter((entry) => entry.source === "provider");

  const kinds = [...byKind]
    .map(([kind, count]) => `${String(count)} ${kind}`)
    .join(", ");

  return [
    {
      message: `The config writes ${String(written.length)} of ${String(actions.length)} action keys (${kinds}) that the authorization provider "${config.authorization.name}" could supply through actionKeys, which already supplies ${String(supplied.length)}. Run \`better-supabase config actions --json\` to list them, and move each key into the provider's actionKeys so one place names the keys the provider checks.`,
      target: "authorization.actionKeys",
    },
  ];
}

export const AUTHORIZATION_RULES: readonly Rule[] = [
  {
    code: "BS430",
    severity: "error",
    title: "A function the provider shares per tenant reads past its tables",
    description:
      "An authorization provider's `sharedFunctions` names the functions a `share: \"tenant\"` fill of `bsb.durableCached` or `bsb.remote` may call, with the tables each reads and the permissions those reads check. One entry then serves every caller with the grant, so the function must return the same rows to each of them. Doctor reads each function from the catalog and lists every reason it fails, in one finding: it is security definer, isn't `language sql` (doctor can't read a PL/pgSQL body), is volatile, has no body or one that doesn't parse, reads the caller (`current_user`, `session_user`, any `auth.*` function, `current_setting`, `current_user_id`), reads a table (resolved through its `search_path`) that its `tables` don't list, calls a function in a schema doctor didn't read, or calls a function in the read schemas that isn't admitted. A call is admitted when `sharedFunctions` lists the callee (whose reads must stay inside this entry's tables), when the callee is a `better_supabase` helper that passes the same check on its own, or when the callee is one of the provider's `permissionFilters`, the permission key is a string literal (or an array literal of string literals) that the entry's `permissions` lists, and, with `tenantArgument`, the tenant argument is the function's own tenant parameter (`p_<tenant column>`, `_<tenant column>` or the bare column name). Names match as `schema.name`, with `public` for a bare name. It also reports a listed table that the provider's `tables` doesn't share per tenant, and a function or table the database lacks. `better-supabase config functions --shareable <glob>` runs the same check on functions before they are listed.",
    check: functionShares,
  },
  {
    code: "BS428",
    severity: "error",
    title: "A table the provider shares per tenant has row-level reads",
    description:
      'An authorization provider\'s `tables` says which tables every caller with the same permissions in a tenant reads alike (`share: "tenant"`), so `bsb.durableCached` and `bsb.remote` with `share: "tenant"` key one entry on the tenant and the grant instead of the user. Doctor reads each table\'s select policies for `authenticated` and reports a `tenant` table whose policies filter by the caller (`auth.uid()`, `auth.jwt()`, `current_user_id()`) or don\'t pin the tenant column to a tenant the caller acts in, a table whose policies check other provider keys than its `permissions`, and a name the database lacks.',
    check: tableShares,
  },
  {
    code: "BS652",
    severity: "error",
    title: "App share disagrees with the provider",
    description:
      "An entry of `shares.tables` or `shares.functions` names a table or function the authorization provider already declares, with a different `share` or `permissions`. The two would tell gen different keys for one shared entry. Make them match, or remove one. An identical entry is a restated default (BS427).",
    check: shareConflicts,
  },
  {
    code: "BS427",
    severity: "warning",
    title: "Config restates its default",
    description:
      "A config entry equals the value the render uses without it, so it is a second copy that goes stale and hides the entries that matter. Doctor reports an identity mapping for an optional column (`columns.<table>.<column>` set to the column's default name, which only a `{ column, required: true }` entry still enforces) when a render without it gives the same files, a `null` for a column the view lacks anyway, an empty `columns`, `values` or `tables` map, `columns.<table>.tenant` equal to `sql.tenantColumn`, and a value equal to the authorization provider's (`platformRoles`, a role source's `through`, a membership's `disabledAt`, `suspension`, `tokenHook.function` for `impersonation.options.claimsHook`). The provider kinds are reported under the provider access model only, and `disabled.userKey` only when `disabled.user` is unset or equal to the provider's. Doctor also renders without each `permissions` key and each `options` entry (and each `sameTenant` element) of an installed block, and reports the ones whose removal leaves every file unchanged: a permission key the block would pick anyway, an option equal to its default, a `sameTenant` entry the schema already derives. `better-supabase codemod config --prune` removes each one when the render stays the same. It replaces BS426, whose code stays reserved.",
    check: restatedDefaults,
  },
  {
    code: "BS715",
    severity: "info",
    title: "Action keys the provider could supply",
    description:
      "Under the provider access model, the config writes action keys (`blocks.<name>.permissions`, `recordTypes.<type>.permissions`, a bucket's `policy.access`) that the authorization provider's `actionKeys` could name instead. Doctor counts them by kind and counts the keys `actionKeys` already supplies. `better-supabase config actions --json` lists every action with the key it resolves to and whether the config, the provider or the block's default named it. An entry equal to the provider's key is BS427; this count is about keys the provider does not name yet.",
    check: providerKeyCount,
  },
  {
    code: "BS214",
    severity: "error",
    title:
      "Permission the provider's SQL functions don't fully answer in a Storage or Realtime policy",
    description:
      "An access policy on a bucket or topic that reaches the authorization provider's functions (through `sql` templates, or through the access contract under the `provider` model) decides by role and scope only. A permission whose `authorization.permissions` entry isn't `sqlComplete: true` would grant every object or topic in the scope, so it is reported, and so is a key the provider doesn't list or every key when it lists no permissions. A scope the provider doesn't declare, and a key checked at another scope than its entry's `scopes`, are reported too. Doctor reads the keys from `buckets` in the config and from the generated `bsb_` policies on `storage.objects` and `realtime.messages`. It also warns when a bucket's `sql` templates differ from the provider's `idsWith` and `isPlatform`, since a copy goes stale when the provider changes; `sql: \"provider\"` renders them at `gen` time instead.",
    check: (context) => {
      const provider = context.config.authorization;

      if (!provider) {
        return [];
      }

      const findings: FindingInput[] = [];

      for (const { bucket, keys, scope } of providerBucketKeys(
        context.config,
      )) {
        for (const key of keys) {
          for (const message of placementProblems(
            provider,
            { key, scope },
            `buckets.${bucket} ("${key}")`,
          )) {
            findings.push({ message, target: `buckets.${bucket}:${key}` });
          }

          const problem = unsafeKey(provider, key);

          if (!problem) {
            continue;
          }

          findings.push({
            message: `buckets.${bucket} uses "${key}", which ${problem.reason}. The bucket policy could grant every object in the scope. ${problem.fix}`,
            target: `buckets.${bucket}:${key}`,
          });
        }
      }

      for (const [bucket, entry] of Object.entries(context.config.buckets)) {
        const sql =
          typeof entry.policy === "object" ? entry.policy.sql : undefined;

        if (typeof sql !== "object") {
          continue;
        }

        const stale = (["idsWith", "isPlatform"] as const).filter(
          (name) => sql[name] !== provider.functions[name],
        );

        if (stale.length === 0) {
          continue;
        }

        findings.push({
          severity: "warning",
          message: `buckets.${bucket} copies sql templates that differ from ${providerLabel(provider)}'s ${stale.join(" and ")}. Set sql: "provider" so gen renders the provider's templates.`,
          target: `buckets.${bucket}.policy.sql`,
        });
      }

      for (const policy of providerPolicies(provider, context.sqlFiles ?? [])) {
        const seen = new Set<string>();

        for (const call of policy.calls) {
          for (const message of placementProblems(
            provider,
            call,
            `Policy "${policy.name}" on ${policy.table}`,
          )) {
            if (seen.has(message)) {
              continue;
            }

            seen.add(message);
            findings.push({
              message,
              target: `${policy.table}.${policy.name}:${call.key}`,
              location: { file: policy.file, line: policy.line },
            });
          }
        }

        for (const key of new Set(policy.calls.map((call) => call.key))) {
          const problem = unsafeKey(provider, key);

          if (!problem) {
            continue;
          }

          findings.push({
            message: `Policy "${policy.name}" on ${policy.table} passes "${key}" to the provider's SQL functions, but it ${problem.reason}. ${problem.fix}`,
            target: `${policy.table}.${policy.name}:${key}`,
            location: { file: policy.file, line: policy.line },
          });
        }
      }

      return findings;
    },
  },
  {
    code: "BS408",
    severity: "warning",
    title: "The entitlements module can't read the provider's memberships",
    description:
      "With `auth.entitlements.memberships: 'provider'` (the default with `authorization`), the `entitlements` SQL module reads memberships through the provider's `memberIds` template (in `has_entitlement`, as `authenticated`) and `memberIdsFor` (in `feature_claims`, which the provider's hook calls as `supabase_auth_admin`). Doctor warns when the provider can't back that mode (no tenant scope, an id type the module doesn't render, no `memberIds` or `memberIdsFor`), when its hook doesn't fill `auth.claims.features` from `better_supabase.feature_claims` (unless `auth.entitlements.claim` is `false`), when no membership table covers the tenant scope, and when a function those templates call is missing from `authorization.requires`, not executable by that role, or not in the database.",
    check: (context) => {
      if (!context.config.blockNames.includes("entitlements")) {
        return [];
      }

      const mode = entitlementsMode(context.config);

      if (mode.kind === "tenant") {
        return [];
      }

      if (mode.kind === "invalid") {
        return [{ message: mode.problem, target: "entitlements.memberships" }];
      }

      const provider = context.config.authorization!;
      const label = providerLabel(provider);
      const findings: FindingInput[] = [];
      const features = context.config.claims.features;
      const hook = provider.tokenHook;

      if (hook && context.config.entitlements.claim !== false) {
        const claims = hook.registeredClaims ?? [];
        const featureClaim = claims.find((claim) => claim.name === features);

        if (featureClaim?.function !== "better_supabase.feature_claims") {
          const registered = claims.find(
            (claim) => claim.function === "better_supabase.feature_claims",
          );

          findings.push({
            message: registered
              ? `The hook of ${label} fills the "${registered.name}" claim from better_supabase.feature_claims, but auth.claims.features is "${features}", so hasEntitlement() never finds the plan features. Set auth.claims.features to "${registered.name}".`
              : featureClaim
                ? `The hook of ${label} fills the "${features}" claim from ${featureClaim.function}, not better_supabase.feature_claims, so the claim doesn't carry the entitlements module's features. Point the provider's "${features}" claim at better_supabase.feature_claims.`
                : `The hook of ${label} has no "${features}" claim, so it never writes the plan features hasEntitlement() reads. Have it fill "${features}" from better_supabase.feature_claims, or set \`auth.entitlements.claim: false\` to keep the features out of the token and check them in SQL with has_entitlement.`,
            target: `claims.${features}`,
          });
        }
      }

      const scope = mode.provider.scope;

      if (provider.memberships === undefined) {
        findings.push({
          severity: "info",
          message: `${label} lists no authorization.memberships, so entitlement_members() can't tell which tables hold "${scope}" memberships and plan changes never invalidate sessions.`,
          target: "authorization.memberships",
        });
      } else if (mode.provider.memberships.length === 0) {
        findings.push({
          message: `${label} maps no membership table to scope "${scope}", so entitlement_members() finds no users and plan changes never invalidate sessions. Add a membership table for "${scope}" to the provider.`,
          target: "authorization.memberships",
        });
      }

      for (const requirement of entitlementRequirements(mode.provider)) {
        const problem = requirementProblem(
          context,
          provider,
          requirement,
          requirement.caller,
        );

        if (!problem) {
          continue;
        }

        findings.push({
          ...(requirement.kind === "member-for" &&
          problem.message.includes("may execute")
            ? { severity: "info" as const }
            : {}),
          message: problem.message,
          target: requirement.function,
        });
      }

      return findings;
    },
  },
  {
    code: "BS409",
    severity: "warning",
    title: "The authorization provider and the better-supabase config disagree",
    description:
      "The provider's hook writes the active tenant to `tokenHook.tenantClaim`, and its tenant scope is `tenantScope`. Doctor warns when `auth.tenant.claim` names another claim (the tenant plugin, guards and RLS would read a claim the hook never writes), notes when `auth.claims.scope` is neither `tenant` nor the provider's tenant scope, warns when the provider's `tokenHook.activeOrganizationFrom` differs from `blocks.permissions.activeTenant` (where `switch_organization` writes the active organization), notes when the provider sets `suspension` or `roleSources` but `blocks.permissions.model` is not `provider` (only that model reads them), warns under that model when `blocks.permissions.disabled.user` or `.tenant` overrides the provider's `suspension` with the other form (the column form `schema.table.column` lets a user or tenant with no row through, the row form disables it), notes when `functions.canApprove` or `approvals.distinctApprover` is set (both are ignored; `isApprover` decides), warns when a function template uses a placeholder it does not take, and reports the `problems` the provider found while it was built.",
    check: (context) => {
      const provider = context.config.authorization;

      if (!provider) {
        return [];
      }

      const label = providerLabel(provider);

      const findings: FindingInput[] = (provider.problems ?? []).map(
        (problem) => ({
          message: `${label}: ${problem}`,
          target: "authorization",
        }),
      );

      const tenantClaim = provider.tokenHook?.tenantClaim;

      if (
        tenantClaim !== undefined &&
        tenantClaim !== context.config.claims.tenant
      ) {
        findings.push({
          message: `The hook of ${label} writes the active tenant to "${tenantClaim}", but auth.tenant.claim is "${context.config.claims.tenant}". Set auth.tenant.claim to "${tenantClaim}", or change the provider's tenant claim.`,
          target: "claims.tenant",
        });
      }

      const readsFrom = provider.tokenHook?.activeOrganizationFrom;

      const writesTo =
        context.config.blocks.permissions?.activeTenant ??
        DEFAULT_ACTIVE_TENANT;

      if (
        readsFrom !== undefined &&
        activeTenantLabel(readsFrom) !== activeTenantLabel(writesTo)
      ) {
        findings.push({
          message: `The hook of ${label} reads the active organization from ${activeTenantLabel(readsFrom)}, but switch_organization writes it to ${activeTenantLabel(writesTo)} (blocks.permissions.activeTenant), so switching never changes the token. Set blocks.permissions.activeTenant to match the provider's tokenHook.activeOrganizationFrom (${JSON.stringify(readsFrom)}), or change that fact in the provider. Leave both unset when the request resolves the tenant: "resolver" is the default.`,
          target: "blocks.permissions.activeTenant",
        });
      }

      const scope = context.config.claims.scope;

      if (scope !== "tenant" && scope !== provider.tenantScope) {
        findings.push({
          severity: "info",
          message: `auth.claims.scope is "${scope}", but the tenant scope of ${label} is "${provider.tenantScope}". The tenant module's membership claims then use another scope than the provider's. Set auth.claims.scope to "${provider.tenantScope}" (or "tenant").`,
          target: "claims.scope",
        });
      }

      const model = context.config.blocks.permissions?.model ?? "roles";

      const unread = [
        ...(provider.suspension ? ["suspension"] : []),
        ...(provider.roleSources && provider.roleSources.length > 0
          ? ["roleSources"]
          : []),
      ];

      if (model !== "provider" && unread.length > 0) {
        findings.push({
          severity: "info",
          message: `${label} sets ${unread.join(" and ")}, but blocks.permissions.model is "${model}", so the SQL modules ignore ${unread.length > 1 ? "them" : "it"}. Set blocks.permissions.model to "provider" to use them, or set blocks.permissions.disabled yourself.`,
          target: `authorization.${unread[0]!}`,
        });
      }

      if (model === "provider" && provider.suspension) {
        const disabled = context.config.blocks.permissions?.disabled ?? {};

        for (const key of ["user", "tenant"] as const) {
          const ours = disabled[key];
          const theirs = provider.suspension[key];

          if (
            ours === undefined ||
            theirs === undefined ||
            typeof ours === typeof theirs
          ) {
            continue;
          }

          findings.push({
            message: `blocks.permissions.disabled.${key} overrides the suspension.${key} of ${label} with another check. ${describeDisabledForm("The config", key, ours)} ${describeDisabledForm("The provider", key, theirs)} Remove blocks.permissions.disabled.${key} to use the provider's check, or give both the same form.`,
            target: `blocks.permissions.disabled.${key}`,
          });
        }
      }

      // oxlint-disable-next-line typescript/no-deprecated -- reports the ignored v1 field
      if (provider.functions.canApprove !== undefined) {
        findings.push({
          severity: "info",
          message: `${label} sets functions.canApprove, which is ignored. isApprover decides, and it always refuses the requester.`,
          target: "authorization.functions.canApprove",
        });
      }

      // oxlint-disable-next-line typescript/no-deprecated -- reports the ignored v1 field
      if (provider.approvals?.distinctApprover !== undefined) {
        findings.push({
          severity: "info",
          message: `${label} sets approvals.distinctApprover, which is ignored. isApprover decides.`,
          target: "authorization.approvals.distinctApprover",
        });
      }

      for (const [name, template] of Object.entries(provider.functions)) {
        if (typeof template !== "string") {
          continue;
        }

        for (const problem of templatePlaceholderProblems(name, template)) {
          findings.push({
            message: `${label}: ${problem}`,
            target: `authorization.functions.${name}`,
          });
        }
      }

      return findings;
    },
  },
  {
    code: "BS411",
    severity: "error",
    title: "The provider access model can't use the authorization provider",
    description:
      "With `blocks.permissions.model: 'provider'`, the `access` module fills the provider's `idsWith` template for tenant checks and `isPlatform` for platform checks, at its tenant scope. Doctor reports a config without `authorization`, a tenant scope or id type the module can't render, a function those templates call that `authorization.requires` doesn't list, doesn't let `authenticated` execute or the database lacks, and every module permission key (from `modulePermissionKeys`) the provider doesn't mark `sqlComplete: true`, since its functions are trusted with role and scope only. It warns when neither `blocks.permissions.functions.canAssign` nor the provider's `canAssign` is set, because only the service role then assigns roles, and when an installed module calls a template the provider doesn't set (`idsWithFor` and `isPlatformFor` to check another user, `canAssignFor` to recheck an inviter). It reports at info level when leave, expenses or time entries are installed and the provider sets no `approverFor` or `managedUsers`. It also warns when `blocks.memberships.options.roles.many` is on and none of the provider's `memberships` names a `rolesTable`, since the provider then sees one role per member.",
    check: (context) => {
      const mode = accessModule(context);

      if (mode.kind === "off") {
        return [];
      }

      if (mode.kind === "invalid") {
        return [{ message: mode.problem, target: "authorization" }];
      }

      const provider = context.config.authorization!;
      const findings: FindingInput[] = [];

      for (const requirement of accessRequirements(mode.access)) {
        const problem = requirementProblem(
          context,
          provider,
          requirement,
          "the provider access model (can() and the SQL modules)",
        );

        if (problem) {
          findings.push({
            message: problem.message,
            target: requirement.function,
          });
        }
      }

      try {
        findings.push(
          ...catalogKeyProblems(provider, providerKeyUses(provider)),
          ...moduleKeyProblems(
            provider,
            modulePermissionKeys(
              context.config.blocks,
              context.config.blockNames,
              context.config.subjects,
              provider.actionKeys,
            ),
          ),
        );
      } catch (error) {
        if (!(error instanceof FormerPermissionKeyError)) {
          throw error;
        }

        findings.push({
          message: `${error.message} A former permission key stops this check; the rest of doctor still runs.`,
          target: error.path,
        });
      }

      const canAssign =
        context.config.blocks.permissions?.functions?.canAssign ??
        provider.functions.canAssign;

      if (canAssign === undefined) {
        findings.push({
          severity: "warning",
          message: `Neither blocks.permissions.functions.canAssign nor ${providerLabel(provider)} sets canAssign, so under the provider model only the service role assigns roles: the memberships guard refuses every membership a member adds or changes. Use a provider that sets authorization.functions.canAssign, or set blocks.permissions.functions.canAssign.`,
          target: "blocks.permissions.functions.canAssign",
        });
      }

      const roles = context.config.blocks["memberships"]?.options?.["roles"];

      const many =
        typeof roles === "object" &&
        roles !== null &&
        "many" in roles &&
        roles.many === true;

      if (
        many &&
        (provider.memberships ?? []).length > 0 &&
        !(provider.memberships ?? []).some(
          (membership) => membership.rolesTable !== undefined,
        )
      ) {
        findings.push({
          severity: "warning",
          message: `blocks.memberships.options.roles.many keeps several roles per member in better_supabase.membership_roles, but ${providerLabel(provider)} reads one role per membership: none of its authorization.memberships sets rolesTable. A member's extra roles then grant nothing through the provider. Use a provider that reads the role set, or turn roles.many off.`,
          target: "blocks.memberships.options.roles",
        });
      }

      findings.push(...missingTemplates(context, provider));

      return findings;
    },
  },
  {
    code: "BS413",
    severity: "warning",
    title: "Support sessions are not tied to the provider's read-only check",
    description:
      "Support sessions default to read-only. Write functions refuse them through the built-in act check, or through authorization.functions.actorMayWrite when the provider sets it. With the provider access model, doctor warns when support is installed and actorMayWrite is missing, so the provider's helper is not the one the writes call.",
    check: (context) => {
      if (!context.config.blockNames.includes("impersonation")) {
        return [];
      }

      if (
        (context.config.blocks.permissions?.model ?? "roles") !== "provider"
      ) {
        return [];
      }

      const provider = context.config.authorization;

      if (
        provider === undefined ||
        provider.functions.actorMayWrite !== undefined
      ) {
        return [];
      }

      return [
        {
          message: `Support sessions are installed and blocks.permissions.model is "provider", but ${providerLabel(provider)} does not set authorization.functions.actorMayWrite. Writes use the built-in act check. Set actorMayWrite to the provider's read-only helper.`,
          target: "authorization.functions.actorMayWrite",
        },
      ];
    },
  },
  {
    code: "BS414",
    severity: "warning",
    title: "Access contract answers from built-in roles next to a provider",
    description:
      "With `authorization` set, `blocks.permissions.model` defaults to `provider`, so `better_supabase.can()` and `better_supabase.tenant_ids_with()` answer from the provider's templates. When the config sets another model, those functions answer from the built-in roles instead, which the provider never sees. Doctor reports each policy and each function in `schemas` that calls them, so a check that looks provider-backed is not silently role-backed.",
    check: (context) => {
      const provider = context.config.authorization;
      const model = context.config.blocks.permissions?.model;

      if (
        provider === undefined ||
        !context.config.blockNames.includes("permissions") ||
        model === undefined ||
        model === "provider"
      ) {
        return [];
      }

      const why = `blocks.permissions.model is "${model}", so it answers from the built-in roles, not ${providerLabel(provider)}. Remove the model to use the provider, or call the provider's function directly.`;
      const findings: FindingInput[] = [];

      for (const table of catalogOf(context).tables) {
        for (const policy of table.policies) {
          const calls = contractCalls(
            `${policy.using ?? ""} ${policy.check ?? ""}`,
          );

          if (calls.length === 0) {
            continue;
          }

          findings.push({
            message: `Policy "${policy.name}" on ${qualified(table)} calls ${calls.join(" and ")}, but ${why}`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          });
        }
      }

      for (const fn of context.snapshot.generator.functions) {
        if (
          fn.schema === "better_supabase" ||
          !context.config.schemas.includes(fn.schema) ||
          !fn.definition
        ) {
          continue;
        }

        const calls = contractCalls(fn.definition);

        if (calls.length === 0) {
          continue;
        }

        findings.push({
          message: `${fn.schema}.${fn.name} calls ${calls.join(" and ")}, but ${why}`,
          target: `${fn.schema}.${fn.name}`,
        });
      }

      return findings;
    },
  },
  {
    code: "BS334",
    severity: "info",
    title: "A policy checks a role name instead of a permission",
    description:
      "`member_organization_ids()`, `has_organization_role()` and `organization_member_role()` answer by role name. Under an authorization provider they take membership from its `memberIds`, but a role list in the policy still names roles the provider may not have. `better_supabase.tenant_ids_with('<permission>')` and `member_can()` check a permission, so they follow renames, the provider and the delegation cap. Doctor reports each app policy and each function in `schemas` that calls a role helper.",
    check: (context) => {
      if (!context.config.blockNames.includes("memberships")) {
        return [];
      }

      const findings: FindingInput[] = [];

      const advice =
        "check a permission with better_supabase.tenant_ids_with('<permission>') or member_can() instead, so it follows the provider and the delegation cap.";

      for (const table of catalogOf(context).tables) {
        if (table.schema === "better_supabase") {
          continue;
        }

        for (const policy of table.policies) {
          if (/^bsb?_/.test(policy.name)) {
            continue;
          }

          const calls = roleHelperCalls(
            `${policy.using ?? ""} ${policy.check ?? ""}`,
          );

          if (calls.length === 0) {
            continue;
          }

          findings.push({
            message: `Policy "${policy.name}" on ${qualified(table)} calls ${calls.join(" and ")}; ${advice}`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          });
        }
      }

      for (const fn of context.snapshot.generator.functions) {
        if (
          fn.schema === "better_supabase" ||
          !context.config.schemas.includes(fn.schema) ||
          !fn.definition
        ) {
          continue;
        }

        const calls = roleHelperCalls(fn.definition);

        if (calls.length === 0) {
          continue;
        }

        findings.push({
          message: `${fn.schema}.${fn.name} calls ${calls.join(" and ")}; ${advice}`,
          target: `${fn.schema}.${fn.name}`,
        });
      }

      return findings;
    },
  },
  {
    code: "BS416",
    severity: "warning",
    title: "isApprover has no branch for support sessions",
    description:
      "With the provider access model, the `impersonation` module asks `authorization.functions.isApprover` who may approve a support request, with `{kind}` set to `'support-session'`, instead of its built-in platform check. A template that only handles `'ai-tool'` answers false, so no admin can approve a support request and every start that needs a second admin stays pending. Doctor warns when the template, and every function it calls, never names `support-session`.",
    check: (context) => {
      const provider = context.config.authorization;
      const support = context.config.blocks["impersonation"];
      const isApprover = provider?.functions.isApprover;

      if (
        provider === undefined ||
        isApprover === undefined ||
        !context.config.blockNames.includes("impersonation") ||
        (context.config.blocks.permissions?.model ?? "roles") !== "provider" ||
        support?.options?.["approval"] === "none"
      ) {
        return [];
      }

      if (isApprover.includes(SUPPORT_SESSION_APPROVAL)) {
        return [];
      }

      const called = new Set(templateCalls(isApprover));

      const handled = context.snapshot.generator.functions.some(
        (fn) =>
          [...called].some((name) =>
            sameTemplateFunction(name, `${fn.schema}.${fn.name}`),
          ) && fn.definition.includes(SUPPORT_SESSION_APPROVAL),
      );

      if (handled) {
        return [];
      }

      return [
        {
          message: `Support sessions are installed, but ${providerLabel(provider)}'s isApprover template never handles {kind} = '${SUPPORT_SESSION_APPROVAL}', so it answers false and no admin can approve a support request. Add a '${SUPPORT_SESSION_APPROVAL}' branch (for example platform staff with the support permission), or set blocks['impersonation'].options.approval to "none".`,
          target: "authorization.functions.isApprover",
        },
      ];
    },
  },
  {
    code: "BS417",
    severity: "warning",
    title: "The provider declares teams but sets no teamIdsOf template",
    description:
      "With the provider access model, `team_ids_of()` and the team sharing in `saved-views` and `collections` call `authorization.functions.teamIdsOf` for a caller's teams. Without it, `team_ids_of()` reads the teams block's own `team_members`, which a provider that keeps its own teams never fills, and `saved-views` and `collections` without the teams block share with no team. Doctor warns when the provider declares a `team` scope, one of those blocks is installed, and the template is unset.",
    check: (context) => {
      const provider = context.config.authorization;

      if (
        provider === undefined ||
        provider.functions.teamIdsOf !== undefined ||
        (context.config.blocks.permissions?.model ?? "roles") !== "provider" ||
        !provider.scopes.some((scope) => TEAM_SCOPE.test(scope.name))
      ) {
        return [];
      }

      const sharing = TEAM_BLOCKS.filter((name) =>
        context.config.blockNames.includes(name),
      );

      if (sharing.length === 0) {
        return [];
      }

      return [
        {
          message: `${providerLabel(provider)} declares a team scope, but sets no authorization.functions.teamIdsOf, so ${sharing.join(", ")} can't see its teams. Set teamIdsOf to a set-returning call with {user}, for example "provider.team_ids_of({user})".`,
          target: "authorization.functions.teamIdsOf",
        },
      ];
    },
  },
];

const TEAM_SCOPE = /^teams?$/;

const TEAM_BLOCKS = ["teams", "saved-views", "collections"] as const;

const TEMPLATE_CALL =
  /\b("?[a-z_][a-z0-9_$]*"?)\s*\.\s*("?[a-z_{][a-z0-9_${}]*"?)\s*\(/gi;

/** The `schema.function` names a template calls, lowercased and unquoted. */
function templateCalls(template: string): string[] {
  return [...withoutStrings(template).matchAll(TEMPLATE_CALL)].map((match) =>
    `${match[1]!}.${match[2]!}`.replaceAll('"', "").toLowerCase(),
  );
}

const CONTRACT_CALL =
  /\bbetter_supabase"?\s*\.\s*"?(can|tenant_ids_with)"?\s*\(/gi;

const ROLE_HELPER_CALL =
  /\bbetter_supabase"?\s*\.\s*"?(member_organization_ids|has_organization_role|organization_member_roles?)"?\s*\(/gi;

/** The tenant role helpers `text` calls, outside string literals. */
function roleHelperCalls(text: string): string[] {
  const names = new Set<string>();

  for (const match of withoutStrings(text).matchAll(ROLE_HELPER_CALL)) {
    names.add(`better_supabase.${match[1]!.toLowerCase()}()`);
  }

  return [...names].toSorted();
}

/** The access contract functions `text` calls, outside string literals. */
function contractCalls(text: string): string[] {
  const names = new Set<string>();

  for (const match of withoutStrings(text).matchAll(CONTRACT_CALL)) {
    names.add(`better_supabase.${match[1]!.toLowerCase()}()`);
  }

  return [...names].toSorted();
}
