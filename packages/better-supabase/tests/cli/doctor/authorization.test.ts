import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type {
  Catalog,
  CatalogFunction,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";
import type {
  ActiveTenantSource,
  AuthorizationProvider,
  BetterSupabaseConfig,
} from "../../../src/config/index.ts";
import type { AccessBucketPolicy } from "../../../src/schema/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { providerBucketKeys } from "../../../src/cli/doctor/authorization.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import {
  stubProvider,
  withProvider,
} from "../../fixtures/authorization-provider.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const base = await parseSnapshot(fixture);

/** The fixture with schema `authz` read and `names` defined in it. */
function withAuthz(names: readonly string[]): Snapshot {
  const copy = structuredClone(toCatalog(base)) as {
    -readonly [K in keyof Catalog]: Catalog[K];
  };

  copy.schemas = [...copy.schemas, "authz"];
  const functions = copy.functions as CatalogFunction[];

  for (const name of names) {
    functions.push({ ...functions[0]!, schema: "authz", name });
  }

  return fromCatalog(copy);
}

const SQL = {
  idsWith: stubProvider.functions.idsWith,
  isPlatform: stubProvider.functions.isPlatform,
};

const ALL = stubProvider.requires.map((entry) =>
  entry.function.slice("authz.".length),
);

function context(
  config: Parameters<typeof resolveConfig>[0],
  extra: Partial<DoctorContext> = {},
): DoctorContext {
  return {
    config: resolveConfig(config, "/project"),
    snapshot: base,
    configToml: undefined,
    envFiles: [],
    gitignore: "",
    sources: [],
    ...extra,
  };
}

const rule = (code: string) => RULES.filter((entry) => entry.code === code);

const findings = async (
  code: string,
  config: Parameters<typeof resolveConfig>[0],
  extra: Partial<DoctorContext> = {},
) =>
  (await runRules(context(config, extra), rule(code))).map((finding) => ({
    severity: finding.severity,
    target: finding.target,
    message: finding.message,
  }));

describe("providerBucketKeys", () => {
  it("reads buckets with sql templates, or every access bucket under the provider model", () => {
    const buckets = {
      docs: {
        path: "{organizationId}/{...rest}",
        policy: {
          access: { read: "documents.read", write: "documents.write" },
          sql: SQL,
        },
      },
      avatars: {
        path: "{organizationId}/{...rest}",
        policy: {
          access: { read: "documents.read", write: "documents.write" },
        },
      },
      public: { path: "{...rest}", policy: "public" },
    } as const;

    const config = (model?: "provider") =>
      resolveConfig(
        {
          auth: { authorization: stubProvider },
          database: { buckets },
          ...(model ? { blocks: { permissions: { model } } } : {}),
        },
        "/project",
      );

    expect(providerBucketKeys(config())).toEqual([
      {
        bucket: "docs",
        keys: ["documents.read", "documents.write"],
        scope: "organization",
      },
    ]);
    expect(
      providerBucketKeys(config("provider")).map((entry) => entry.bucket),
    ).toEqual(["docs", "avatars"]);
    expect(
      providerBucketKeys(resolveConfig({ database: { buckets } }, "/project")),
    ).toEqual([]);
  });
});

describe("BS214", () => {
  const bucket = (
    access: AccessBucketPolicy["access"],
    scope?: string,
    provider: AuthorizationProvider = stubProvider,
  ) => ({
    auth: { authorization: provider },
    database: {
      buckets: {
        docs: {
          path: "{organizationId}/{...rest}",
          policy: { access, sql: SQL, ...(scope ? { scope } : {}) },
        },
      },
    },
  });

  it("passes complete keys at their scopes", async () => {
    expect(
      await findings(
        "BS214",
        bucket({ read: "documents.read", write: "documents.read" }, "project"),
      ),
    ).toEqual([]);
    expect(await findings("BS214", {})).toEqual([]);
  });

  it("warns when a bucket's copied templates drift from the provider", async () => {
    const keys = { read: "documents.read", write: "documents.read" };

    const policy = (sql: NonNullable<AccessBucketPolicy["sql"]>) => ({
      auth: { authorization: stubProvider },
      database: {
        buckets: {
          docs: {
            path: "{organizationId}/{...rest}",
            policy: { access: keys, sql },
          },
        },
      },
    });

    expect(
      await findings(
        "BS214",
        policy({
          ...SQL,
          idsWith: "authz.old_ids_with({permission}, {scope})",
        }),
      ),
    ).toEqual([
      {
        severity: "warning",
        target: "buckets.docs.policy.sql",
        message: expect.stringContaining(
          "copies sql templates that differ from the authorization provider (stub)'s idsWith",
        ),
      },
    ]);
    expect(await findings("BS214", policy("provider"))).toEqual([]);
  });

  it("flags incomplete, missing and unknown keys in buckets", async () => {
    expect(
      await findings(
        "BS214",
        bucket({ read: "documents.own", write: "billing.write" }),
      ),
    ).toEqual([
      {
        severity: "error",
        target: "buckets.docs:documents.own",
        message: expect.stringMatching(
          /buckets\.docs uses "documents\.own", which has conditions .*sqlComplete: false/,
        ),
      },
      {
        severity: "error",
        target: "buckets.docs:billing.write",
        message: expect.stringContaining("is not in authorization.permissions"),
      },
    ]);
    expect(
      await findings(
        "BS214",
        bucket(
          { read: "documents.read", write: "documents.read" },
          undefined,
          withProvider({ permissions: undefined }),
        ),
      ),
    ).toMatchObject([
      {
        message: expect.stringContaining(
          "authorization.permissions is not set",
        ),
      },
    ]);
  });

  it("flags undeclared scopes and keys checked at another scope", async () => {
    expect(
      await findings(
        "BS214",
        bucket(
          { read: "documents.read", write: "documents.read" },
          "workspace",
        ),
      ),
    ).toMatchObject([
      {
        message: expect.stringContaining(
          'uses scope "workspace", which the authorization provider (stub) doesn\'t declare',
        ),
      },
    ]);
    expect(
      await findings(
        "BS214",
        bucket({ read: "documents.read", write: "documents.write" }, "project"),
      ),
    ).toMatchObject([
      {
        message: expect.stringContaining(
          'checks "documents.write" at scope "project", but the authorization provider (stub) grants it at "organization"',
        ),
      },
    ]);
  });

  it("reads the keys generated bs_ policies pass to the provider's functions", async () => {
    const sqlFiles = [
      {
        path: "supabase/schemas/900_policies.sql",
        text: [
          `create policy "bsb_docs_read" on "storage"."objects" for select using (bucket_id = 'docs' and (storage.foldername(name))[1] in (select t.id::text from authz.ids_organization('documents.own') as t(id)));`,
          `create policy bsb_topic on realtime.messages for select using (authz.is_platform('platform.admin') or authz.ids_project( 'documents.write' ) is not null);`,
          `create policy "app_docs" on "storage"."objects" for select using (authz.ids_organization('billing.read') is not null);`,
        ].join("\n"),
      },
    ];

    expect(
      await findings(
        "BS214",
        { auth: { authorization: stubProvider } },
        { sqlFiles },
      ),
    ).toEqual([
      {
        severity: "error",
        target: "storage.objects.bsb_docs_read:documents.own",
        message: expect.stringContaining(
          'Policy "bsb_docs_read" on storage.objects passes "documents.own"',
        ),
      },
      {
        severity: "error",
        target: "realtime.messages.bsb_topic:documents.write",
        message: expect.stringContaining('at scope "project"'),
      },
    ]);
  });
});

describe("BS408", () => {
  const config = (
    provider: AuthorizationProvider = stubProvider,
    extra: Parameters<typeof resolveConfig>[0] = {},
  ) => ({ authorization: provider, blocks: ["entitlements"], ...extra });

  it("passes when the provider and the database back the module", async () => {
    expect(
      await findings("BS408", config(), { snapshot: withAuthz(ALL) }),
    ).toEqual([]);
    expect(
      await findings("BS408", { auth: { authorization: stubProvider } }),
    ).toEqual([]);
    expect(
      await findings(
        "BS408",
        config(stubProvider, {
          auth: { entitlements: { memberships: "tenant" } },
        }),
      ),
    ).toEqual([]);
  });

  it("reports a mode the provider can't back", async () => {
    const { memberIds: _, ...functions } = stubProvider.functions;

    expect(
      await findings(
        "BS408",
        config(withProvider({ functions, memberships: [] })),
      ),
    ).toEqual([
      {
        severity: "warning",
        target: "entitlements.memberships",
        message: expect.stringContaining(
          "no authorization.functions.memberIds",
        ),
      },
    ]);
  });

  it("checks the features claim the provider's hook registers", async () => {
    const hook = (
      registeredClaims: { name: string; function: string }[],
    ): AuthorizationProvider =>
      withProvider({
        tokenHook: { ...stubProvider.tokenHook, registeredClaims },
      });

    const snapshot = withAuthz(ALL);

    expect(
      await findings(
        "BS408",
        config(hook([{ name: "features", function: "public.feature_claims" }])),
        { snapshot },
      ),
    ).toMatchObject([
      {
        target: "claims.features",
        message: expect.stringContaining(
          'fills the "features" claim from public.feature_claims, not better_supabase.feature_claims',
        ),
      },
    ]);
    expect(
      await findings(
        "BS408",
        config(
          hook([{ name: "plan", function: "better_supabase.feature_claims" }]),
        ),
        { snapshot },
      ),
    ).toMatchObject([
      {
        message: expect.stringContaining('Set auth.claims.features to "plan"'),
      },
    ]);
    expect(
      await findings("BS408", config(hook([])), { snapshot }),
    ).toMatchObject([
      { message: expect.stringContaining("entitlements.claim: false") },
    ]);
    expect(
      await findings(
        "BS408",
        config(hook([]), { auth: { entitlements: { claim: false } } }),
        { snapshot },
      ),
    ).toEqual([]);
  });

  it("reports memberships that don't cover the tenant scope", async () => {
    const snapshot = withAuthz(ALL);

    expect(
      await findings(
        "BS408",
        config(withProvider({ memberships: undefined })),
        { snapshot },
      ),
    ).toMatchObject([
      { severity: "info", target: "authorization.memberships" },
    ]);
    expect(
      await findings(
        "BS408",
        config(
          withProvider({
            memberships: [
              {
                table: "authz.project_members",
                userColumn: "user_id",
                scope: { value: "project" },
                idColumn: "project_id",
              },
            ],
          }),
        ),
        { snapshot },
      ),
    ).toMatchObject([
      {
        severity: "warning",
        message: expect.stringContaining(
          'maps no membership table to scope "organization"',
        ),
      },
    ]);
  });

  it("reports functions requires doesn't list, a role it doesn't allow, or the database lacks", async () => {
    expect(
      await findings("BS408", config(), {
        snapshot: withAuthz(
          ALL.filter((name) => name !== "member_organization_ids"),
        ),
      }),
    ).toEqual([
      {
        severity: "warning",
        target: "authz.member_organization_ids",
        message: expect.stringContaining(
          "authz.member_organization_ids is not in the database, but has_entitlement calls it",
        ),
      },
    ]);
    expect(
      await findings(
        "BS408",
        config(
          withProvider({
            requires: stubProvider.requires.filter(
              (entry) => entry.function !== "authz.member_organization_ids",
            ),
          }),
        ),
        { snapshot: withAuthz(ALL) },
      ),
    ).toMatchObject([
      {
        message: expect.stringContaining(
          "doesn't list it in authorization.requires",
        ),
      },
    ]);
    expect(
      await findings(
        "BS408",
        config(
          withProvider({
            requires: stubProvider.requires.map((entry) =>
              entry.function === "authz.member_organization_ids_for"
                ? { ...entry, role: "authenticated" }
                : entry,
            ),
          }),
        ),
        { snapshot: withAuthz(ALL) },
      ),
    ).toEqual([
      {
        severity: "info",
        target: "authz.member_organization_ids_for",
        message: expect.stringContaining(
          "feature_claims calls it as supabase_auth_admin",
        ),
      },
    ]);
  });
});

describe("BS409", () => {
  it("passes when the claims match the provider", async () => {
    expect(
      await findings("BS409", {
        auth: { tenant: { claim: "tenant_id" }, authorization: stubProvider },
      }),
    ).toEqual([]);
    expect(await findings("BS409", {})).toEqual([]);
  });

  it("reports the provider's problems, the tenant claim and claims.scope", async () => {
    expect(
      await findings("BS409", {
        auth: {
          authorization: withProvider({
            problems: ["the permission catalog is version 2"],
            tokenHook: { ...stubProvider.tokenHook, tenantClaim: "org_id" },
          }),
          claims: { scope: "workspace" },
        },
      }),
    ).toEqual([
      {
        severity: "warning",
        target: "authorization",
        message:
          "the authorization provider (stub): the permission catalog is version 2",
      },
      {
        severity: "warning",
        target: "claims.tenant",
        message: expect.stringContaining(
          'writes the active tenant to "org_id", but auth.tenant.claim is "tenant_id"',
        ),
      },
      {
        severity: "info",
        target: "claims.scope",
        message: expect.stringContaining(
          'the tenant scope of the authorization provider (stub) is "organization"',
        ),
      },
    ]);
  });

  it("warns when the hook reads the active organization from another place", async () => {
    const reading = (activeOrganizationFrom: ActiveTenantSource) =>
      withProvider({
        tokenHook: { ...stubProvider.tokenHook, activeOrganizationFrom },
      });

    expect(
      await findings("BS409", {
        auth: {
          tenant: { claim: "tenant_id" },
          authorization: reading("claim"),
        },
        blocks: { permissions: { activeTenant: "claim" } },
      }),
    ).toEqual([]);
    expect(
      await findings("BS409", {
        auth: {
          tenant: { claim: "tenant_id" },
          authorization: reading({
            profileColumn: "authz.sessions.organization_id",
          }),
        },
        blocks: { permissions: { activeTenant: "claim" } },
      }),
    ).toEqual([
      {
        severity: "warning",
        target: "blocks.permissions.activeTenant",
        message: expect.stringContaining(
          "reads the active organization from the profile column authz.sessions.organization_id, but switch_organization writes it to the app_metadata claim",
        ),
      },
    ]);
    expect(
      await findings("BS409", {
        auth: {
          tenant: { claim: "tenant_id" },
          authorization: reading("resolver"),
        },
        blocks: { permissions: { activeTenant: "claim" } },
      }),
    ).toEqual([
      expect.objectContaining({
        message: expect.stringContaining("the request (the tenant resolver)"),
      }),
    ]);
  });

  it("notes suspension and role sources the access model ignores", async () => {
    const provider = withProvider({
      suspension: {
        user: { table: "authz.users", id: "id", disabledAt: "disabled_at" },
      },
    });

    expect(
      await findings("BS409", {
        auth: { authorization: provider },
        blocks: { permissions: { model: "roles" } },
      }),
    ).toEqual([
      {
        severity: "info",
        target: "authorization.suspension",
        message: expect.stringContaining(
          'sets suspension, but blocks.permissions.model is "roles"',
        ),
      },
    ]);
    expect(
      await findings("BS409", {
        auth: { authorization: provider },
        blocks: { permissions: { model: "provider" } },
      }),
    ).toEqual([]);
    expect(
      await findings("BS409", {
        auth: {
          authorization: withProvider({
            ...provider,
            roleSources: [
              {
                table: "authz.memberships",
                role: {
                  column: "role_id",
                  through: { table: "authz.roles", id: "id", column: "key" },
                },
              },
            ],
          }),
        },
        blocks: { permissions: { model: "roles" } },
      }),
    ).toEqual([
      expect.objectContaining({
        target: "authorization.suspension",
        message: expect.stringContaining(
          'sets suspension and roleSources, but blocks.permissions.model is "roles", so the SQL modules ignore them',
        ),
      }),
    ]);
  });

  it("warns when blocks.permissions.disabled overrides the suspension with the other form", async () => {
    const provider = withProvider({
      suspension: {
        user: { table: "authz.users", id: "id", disabledAt: "disabled_at" },
        tenant: {
          table: "authz.tenants",
          id: "id",
          status: "state",
          active: ["on"],
        },
      },
    });

    expect(
      await findings("BS409", {
        auth: { authorization: provider },
        blocks: {
          permissions: {
            model: "provider",
            disabled: { user: "public.profiles.banned_at", userKey: "user_id" },
          },
        },
      }),
    ).toEqual([
      {
        severity: "warning",
        target: "blocks.permissions.disabled.user",
        message: expect.stringMatching(
          /column form "public\.profiles\.banned_at".*a user with no row in public\.profiles gets through\..*row form on authz\.users.*a user with no row there is disabled/su,
        ),
      },
    ]);
    expect(
      await findings("BS409", {
        auth: { authorization: provider },
        blocks: {
          permissions: {
            model: "provider",
            disabled: {
              tenant: { table: "public.orgs", id: "id", disabledAt: "off_at" },
            },
          },
        },
      }),
    ).toEqual([]);
    expect(
      await findings("BS409", {
        auth: { authorization: provider },
        blocks: {
          permissions: {
            model: "roles",
            disabled: { user: "public.profiles.banned_at" },
          },
        },
      }),
    ).toEqual([
      expect.objectContaining({ target: "authorization.suspension" }),
    ]);
  });

  it("warns about a placeholder a template does not take", async () => {
    expect(
      await findings("BS409", {
        auth: {
          authorization: withProvider({
            functions: {
              ...stubProvider.functions,
              approverFor: "authz.approver_for({user})",
              managedUsers: "authz.managed({tenant})",
            },
          }),
        },
      }),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "authorization.functions.approverFor",
        message: expect.stringContaining("uses {user}"),
      }),
    ]);
  });
});

describe("BS411", () => {
  const config = (
    provider: AuthorizationProvider | null = stubProvider,
    modules: Record<string, object> = {},
  ): BetterSupabaseConfig => ({
    ...(provider ? { authorization: provider } : {}),
    blocks: { permissions: { model: "provider" }, ...modules },
  });

  const snapshot = withAuthz(ALL);

  it("reports a former permission key instead of aborting", async () => {
    expect(
      await findings(
        "BS411",
        config(stubProvider, {
          audit: { permissions: { view: "audit.view" } },
        }),
        { snapshot },
      ),
    ).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "blocks.audit.permissions.view",
        message: expect.stringContaining('renamed to "read"'),
      }),
    ]);
  });

  it("passes when the provider and the database back the model", async () => {
    expect(await findings("BS411", config(), { snapshot })).toEqual([]);
    expect(
      await findings("BS411", {
        auth: { authorization: stubProvider },
        blocks: { permissions: { model: "roles" } },
      }),
    ).toEqual([]);
  });

  it("reports a config the model can't use", async () => {
    expect(await findings("BS411", config(null))).toEqual([
      {
        severity: "error",
        target: "authorization",
        message: expect.stringContaining("has no authorization"),
      },
    ]);
  });

  it("reports functions the database lacks", async () => {
    expect(
      await findings("BS411", config(), {
        snapshot: withAuthz(ALL.filter((name) => name !== "is_platform")),
      }),
    ).toMatchObject([
      {
        target: "authz.is_platform",
        message: expect.stringContaining(
          "the provider access model (can() and the SQL modules) calls it",
        ),
      },
    ]);
  });

  it("reports module permission keys the provider doesn't mark complete", async () => {
    expect(
      await findings(
        "BS411",
        config(stubProvider, {
          invitations: { permissions: { invite: "documents.own" } },
        }),
        { snapshot },
      ),
    ).toContainEqual({
      severity: "error",
      target: "blocks.invitations.permissions.invite",
      message: expect.stringContaining('checks "documents.own" (invite)'),
    });
  });

  it("warns when the provider reads one role per member and roles.many is on", async () => {
    const membership = {
      table: "authz.members",
      userColumn: "user_id",
      scope: { column: "scope_id" },
      idColumn: "scope_id",
    };

    const many = { memberships: { options: { roles: { many: true } } } };

    expect(
      await findings(
        "BS411",
        config(withProvider({ memberships: [membership] }), many),
        { snapshot },
      ),
    ).toMatchObject([
      { severity: "warning", target: "blocks.memberships.options.roles" },
    ]);
    expect(
      await findings(
        "BS411",
        config(
          withProvider({
            memberships: [{ ...membership, rolesTable: "authz.member_roles" }],
          }),
          many,
        ),
        { snapshot },
      ),
    ).toEqual([]);
  });

  it("warns without canAssign, even with the tenant module", async () => {
    const { canAssign: _, ...functions } = stubProvider.functions;
    const noAssign = withProvider({ functions });

    expect(
      await findings("BS411", config(noAssign), { snapshot }),
    ).toMatchObject([
      { severity: "warning", target: "blocks.permissions.functions.canAssign" },
    ]);
    expect(
      await findings(
        "BS411",
        config(noAssign, {
          permissions: {
            model: "provider",
            functions: { canAssign: "authz.can_assign({tenant}, {role})" },
          },
        }),
        { snapshot },
      ),
    ).toEqual([]);
    expect(
      await findings("BS411", config(noAssign, { memberships: {} }), {
        snapshot,
      }),
    ).toContainEqual(
      expect.objectContaining({
        target: "blocks.permissions.functions.canAssign",
        message: expect.stringContaining("only the service role assigns roles"),
      }),
    );
  });

  it("warns when an installed module calls a template the provider lacks", async () => {
    const {
      idsWithFor: _,
      canAssignFor: __,
      ...functions
    } = stubProvider.functions;

    const partial = withProvider({ functions });

    const result = await findings(
      "BS411",
      config(partial, { invitations: {}, inbox: {} }),
      { snapshot },
    );

    expect(result).toContainEqual({
      severity: "warning",
      target: "authorization.functions.idsWithFor",
      message: expect.stringMatching(
        /The invitations, inbox modules call authorization\.functions\.idsWithFor, which the authorization provider \(stub\) doesn't set/,
      ),
    });
    expect(result).toContainEqual({
      severity: "warning",
      target: "authorization.functions.canAssignFor",
      message: expect.stringContaining("can_assign_as is not written"),
    });
    expect(
      await findings("BS411", config(partial, { inbox: {} }), { snapshot }),
    ).toContainEqual(
      expect.objectContaining({
        message: expect.stringMatching(
          /The inbox module calls authorization\.functions\.idsWithFor/,
        ),
      }),
    );
    expect(
      (
        await findings(
          "BS411",
          config(partial, {
            invitations: {},
            permissions: {
              model: "provider",
              functions: {
                canAssignFor: "authz.can_assign_for({user}, {tenant}, {role})",
              },
            },
          }),
          { snapshot },
        )
      ).map((finding) => finding.target),
    ).not.toContain("authorization.functions.canAssignFor");
    expect(
      (
        await findings("BS411", config(stubProvider, { invitations: {} }), {
          snapshot,
        })
      ).filter((finding) =>
        finding.target?.startsWith("authorization.functions"),
      ),
    ).toEqual([]);
  });
});

describe("BS411 optional templates", () => {
  const config = (options?: { decider: string }): BetterSupabaseConfig => ({
    auth: { authorization: stubProvider },
    blocks: {
      permissions: { model: "provider" },
      expenses: options ? { options } : {},
    },
  });

  const optional = async (options?: { decider: string }) =>
    (await findings("BS411", config(options), { snapshot: withAuthz(ALL) }))
      .filter((finding) => finding.severity === "info")
      .map((finding) => finding.target);

  it("notes optional templates an installed module would read", async () => {
    expect(await optional()).toEqual([
      "authorization.functions.approverFor",
      "authorization.functions.managedUsers",
    ]);
  });

  it("drops approverFor when the module names its own decider", async () => {
    expect(await optional({ decider: "app.decider" })).toEqual([
      "authorization.functions.managedUsers",
    ]);
  });
});

describe("BS427 notNull", () => {
  it.each([
    ["a map by name", { webhooks: {} }],
    ["a list of names", ["webhooks"]],
  ])(
    "reports a gen.functions notNull a block in %s already declares",
    async (_form, blocks) => {
      const result = await findings("BS427", {
        blocks,
        gen: {
          functions: {
            dispatch_webhook: { notNull: true },
            "public.own": { notNull: true },
          },
        },
      });

      expect(result.map((finding) => finding.target)).toContain(
        "gen.functions.dispatch_webhook.notNull",
      );
      expect(result.map((finding) => finding.target)).not.toContain(
        "gen.functions.public.own.notNull",
      );
    },
  );
});

describe("BS427 provider actionKeys", () => {
  const config = (create: string) => ({
    auth: {
      authorization: withProvider({
        // The access model renders only keys the provider answers in SQL.
        permissions: [
          "teams.manage",
          "teams.read",
          "team.create",
          "team.own",
        ].map((key) => ({ key, sqlComplete: true, scopes: ["organization"] })),
        actionKeys: { blocks: { teams: { create: "team.create" } } },
      }),
    },
    blocks: {
      permissions: { model: "provider" as const },
      teams: { permissions: { create } },
    },
  });

  // The render probe judges a block key: without the entry, teams `create`
  // reads the provider's key, so the files stay the same.
  it("reports a block key equal to the provider's once the SQL reads it", async () => {
    const result = await findings("BS427", config("team.create"));

    expect(result.map((finding) => finding.target)).toContain(
      "blocks.teams.permissions.create",
    );
  });

  it("keeps a block key that differs from the provider's", async () => {
    const result = await findings("BS427", config("team.own"));

    expect(result.map((finding) => finding.target)).not.toContain(
      "blocks.teams.permissions.create",
    );
  });
});

describe("BS715", () => {
  const provider = withProvider({
    actionKeys: { blocks: { audit: { export: "audit.export" } } },
  });

  const config = (blocks: object) => ({
    auth: { authorization: provider },
    blocks: { permissions: { model: "provider" as const }, ...blocks },
  });

  it("counts the keys the config writes next to the keys the provider supplies", async () => {
    const result = await findings(
      "BS715",
      config({ audit: { permissions: { read: "mine.read" } } }),
    );

    expect(result).toEqual([
      {
        severity: "info",
        target: "authorization.actionKeys",
        message: expect.stringMatching(
          /writes 1 of \d+ action keys \(1 block\).*already supplies \d+\./u,
        ),
      },
    ]);
  });

  it("is silent when the config writes no key, or the app has no provider", async () => {
    expect(await findings("BS715", config({ audit: {} }))).toEqual([]);
    expect(await findings("BS715", { blocks: { audit: {} } })).toEqual([]);
  });
});

describe("BS414", () => {
  const withContractPolicy = (): Snapshot => {
    const copy = structuredClone(toCatalog(base)) as {
      -readonly [K in keyof Catalog]: Catalog[K];
    };

    const [first] = copy.tables;
    copy.tables = [
      {
        ...first!,
        policies: [
          {
            name: "members read",
            command: "select",
            roles: ["authenticated"],
            permissive: true,
            using:
              "organization_id in (select better_supabase.tenant_ids_with('posts.read'))",
            check: null,
          },
          {
            name: "quoted text only",
            command: "select",
            roles: ["authenticated"],
            permissive: true,
            using: "note = 'better_supabase.can('",
            check: null,
          },
        ],
      },
      ...copy.tables.slice(1),
    ];

    return fromCatalog(copy);
  };

  it("reports access contract calls when the config keeps built-in roles", async () => {
    const result = await findings(
      "BS414",
      {
        auth: { authorization: stubProvider },
        blocks: { memberships: {}, permissions: { model: "roles" } },
      },
      { snapshot: withContractPolicy() },
    );

    expect(result).toHaveLength(1);
    expect(result[0]!.severity).toBe("warning");
    expect(result[0]!.message).toMatch(
      /^Policy "members read" on \S+ calls better_supabase\.tenant_ids_with\(\),/,
    );
    expect(result[0]!.message).toContain('model is "roles"');
  });

  it("stays quiet under the provider model, without a provider or without access", async () => {
    const snapshot = withContractPolicy();

    for (const config of [
      { authorization: stubProvider, blocks: ["memberships", "permissions"] },
      { blocks: { permissions: { model: "roles" as const } } },
      { authorization: stubProvider, blocks: ["memberships"] },
    ]) {
      expect(await findings("BS414", config, { snapshot })).toEqual([]);
    }
  });
});

describe("BS334", () => {
  const withRolePolicies = (): Snapshot => {
    const copy = structuredClone(toCatalog(base)) as {
      -readonly [K in keyof Catalog]: Catalog[K];
    };

    const index = copy.tables.findIndex(
      (table) => table.schema !== "better_supabase",
    );

    const first = copy.tables[index];

    const policy = (name: string, using: string) => ({
      name,
      command: "select" as const,
      roles: ["authenticated"],
      permissive: true,
      using,
      check: null,
    });

    copy.tables = [
      {
        ...first!,
        policies: [
          policy(
            "admins read",
            "organization_id in (select better_supabase.member_organization_ids('{owner,admin}'))",
          ),
          policy(
            "bsb_module_read",
            "organization_id in (select better_supabase.member_organization_ids())",
          ),
          policy(
            "by permission",
            "organization_id in (select better_supabase.tenant_ids_with('posts.read'))",
          ),
          policy("quoted", "note = 'better_supabase.has_organization_role('"),
        ],
      },
      ...copy.tables.filter((_, i) => i !== index),
    ];

    return fromCatalog(copy);
  };

  it("reports app policies that call a role helper", async () => {
    const result = await findings(
      "BS334",
      { blocks: ["memberships", "permissions"] },
      { snapshot: withRolePolicies() },
    );

    expect(result).toHaveLength(1);
    expect(result[0]!.severity).toBe("info");
    expect(result[0]!.message).toMatch(
      /^Policy "admins read" on \S+ calls better_supabase\.member_organization_ids\(\);/,
    );
    expect(result[0]!.message).toContain("tenant_ids_with('<permission>')");
  });

  it("stays quiet without the tenant module", async () => {
    expect(
      await findings("BS334", { blocks: [] }, { snapshot: withRolePolicies() }),
    ).toEqual([]);
  });
});

describe("app functions that call built-in role checks", () => {
  const withFunctions = (
    sources: Record<string, string>,
    schema = "public",
  ): Snapshot => {
    const snapshot = structuredClone(base);

    const functions = snapshot.generator.functions as {
      -readonly [
        K in keyof Snapshot["generator"]["functions"][number]
      ]: Snapshot["generator"]["functions"][number][K];
    }[];

    for (const [name, definition] of Object.entries(sources)) {
      functions.push({ ...functions[0]!, schema, name, definition });
    }

    return snapshot;
  };

  const sources = {
    can_read: "select better_supabase.can('posts.read')",
    admins: "select better_supabase.member_organization_ids('{owner}')",
    plain: "select 1",
    empty: "",
  };

  it("BS414 names an app function that calls the access contract", async () => {
    const result = await findings(
      "BS414",
      {
        auth: { authorization: stubProvider },
        blocks: { memberships: {}, permissions: { model: "roles" } },
      },
      { snapshot: withFunctions(sources) },
    );

    expect(result.map((finding) => finding.target)).toEqual([
      "public.can_read",
    ]);
    expect(result[0]!.message).toMatch(
      /^public\.can_read calls better_supabase\.can\(\), but /,
    );
  });

  it("BS334 names an app function that calls a role helper", async () => {
    const result = await findings(
      "BS334",
      { blocks: ["memberships", "permissions"] },
      { snapshot: withFunctions(sources) },
    );

    expect(result.map((finding) => finding.target)).toEqual(["public.admins"]);
  });

  it("skips functions outside the configured schemas", async () => {
    expect(
      await findings(
        "BS334",
        { blocks: ["memberships", "permissions"] },
        { snapshot: withFunctions(sources, "private") },
      ),
    ).toEqual([]);
  });
});

describe("BS413", () => {
  it("warns when support sessions run under a provider without actorMayWrite", async () => {
    const config = {
      authorization: stubProvider,
      blocks: {
        permissions: { model: "provider" as const },
        impersonation: {},
      },
    };

    expect(await findings("BS413", config)).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "authorization.functions.actorMayWrite",
      }),
    ]);
    expect(
      await findings("BS413", {
        auth: {
          authorization: {
            ...stubProvider,
            functions: {
              ...stubProvider.functions,
              actorMayWrite: "authz.actor_may_write()",
            },
          },
        },
        blocks: config.blocks,
      }),
    ).toEqual([]);
    expect(
      await findings("BS413", {
        auth: { authorization: stubProvider },
        blocks: { permissions: { model: "provider" } },
      }),
    ).toEqual([]);
    expect(
      await findings("BS413", {
        auth: { authorization: stubProvider },
        blocks: { permissions: { model: "roles" }, impersonation: {} },
      }),
    ).toEqual([]);
  });
});

describe("BS416", () => {
  const aiOnly: AuthorizationProvider = {
    ...stubProvider,
    functions: {
      ...stubProvider.functions,
      isApprover:
        "({kind} = 'ai-tool' and authz.is_platform('ai.approve') and {requester} <> auth.uid())",
    },
  };

  const blocks = {
    permissions: { model: "provider" as const },
    impersonation: {},
  };

  it("warns when isApprover never handles support-session", async () => {
    expect(
      await findings("BS416", { auth: { authorization: aiOnly }, blocks }),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "authorization.functions.isApprover",
      }),
    ]);
  });

  it("passes when the template or a function it calls names support-session", async () => {
    const inline: AuthorizationProvider = {
      ...stubProvider,
      functions: {
        ...stubProvider.functions,
        isApprover:
          "(case {kind} when 'support-session' then authz.is_platform('support.approve') else false end)",
      },
    };

    expect(
      await findings("BS416", { auth: { authorization: inline }, blocks }),
    ).toEqual([]);

    const delegated: AuthorizationProvider = {
      ...stubProvider,
      functions: {
        ...stubProvider.functions,
        isApprover: "authz.is_approver({kind}, {subject}, {tenant})",
      },
    };

    const snapshot: Snapshot = {
      ...base,
      generator: {
        ...base.generator,
        functions: [
          ...base.generator.functions,
          {
            ...base.generator.functions[0]!,
            schema: "authz",
            name: "is_approver",
            definition:
              "select case kind when 'support-session' then true else false end",
          },
        ],
      },
    };

    expect(
      await findings(
        "BS416",
        { auth: { authorization: delegated }, blocks },
        { snapshot },
      ),
    ).toEqual([]);
    expect(
      await findings("BS416", { auth: { authorization: delegated }, blocks }),
    ).toHaveLength(1);
  });

  it("stays quiet without support sessions, isApprover, the provider model or approvals", async () => {
    expect(
      await findings("BS416", {
        auth: { authorization: aiOnly },
        blocks: { permissions: { model: "provider" } },
      }),
    ).toEqual([]);
    expect(
      await findings("BS416", {
        auth: { authorization: stubProvider },
        blocks,
      }),
    ).toEqual([]);
    expect(
      await findings("BS416", {
        auth: { authorization: aiOnly },
        blocks: { permissions: { model: "roles" }, impersonation: {} },
      }),
    ).toEqual([]);
    expect(
      await findings("BS416", {
        auth: { authorization: aiOnly },
        blocks: {
          permissions: { model: "provider" },
          impersonation: { options: { approval: "none" } },
        },
      }),
    ).toEqual([]);
  });
});

describe("BS417", () => {
  const withTeams: AuthorizationProvider = {
    ...stubProvider,
    scopes: [
      ...stubProvider.scopes,
      { name: "team", idType: "uuid", parent: "organization" },
    ],
  };

  const blocks = {
    permissions: { model: "provider" as const },
    "saved-views": {},
  };

  it("warns when the provider declares teams without teamIdsOf", async () => {
    expect(
      await findings("BS417", { auth: { authorization: withTeams }, blocks }),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "authorization.functions.teamIdsOf",
        message: expect.stringContaining("saved-views"),
      }),
    ]);
  });

  it("stays quiet with the template, without teams, team blocks or the provider model", async () => {
    expect(
      await findings("BS417", {
        auth: {
          authorization: {
            ...withTeams,
            functions: {
              ...withTeams.functions,
              teamIdsOf: "authz.team_ids_of({user})",
            },
          },
        },
        blocks,
      }),
    ).toEqual([]);
    expect(
      await findings("BS417", {
        auth: { authorization: stubProvider },
        blocks,
      }),
    ).toEqual([]);
    expect(
      await findings("BS417", {
        auth: { authorization: withTeams },
        blocks: { permissions: { model: "provider" } },
      }),
    ).toEqual([]);
    expect(
      await findings("BS417", {
        auth: { authorization: withTeams },
        blocks: { permissions: { model: "roles" }, "saved-views": {} },
      }),
    ).toEqual([]);
  });
});

describe("BS428", () => {
  const withSelect = (using: string): { snapshot: Snapshot; name: string } => {
    const copy = structuredClone(toCatalog(base)) as {
      -readonly [K in keyof Catalog]: Catalog[K];
    };

    const [first] = copy.tables;
    copy.tables = [
      {
        ...first!,
        rls: true,
        policies: [
          {
            name: "members read",
            command: "select",
            roles: ["authenticated"],
            permissive: true,
            using,
            check: null,
          },
        ],
      },
      ...copy.tables.slice(1),
    ];

    return { snapshot: fromCatalog(copy), name: first!.name };
  };

  const PINNED =
    "organization_id in (select authz.ids_organization('customer.read'))";

  const run = (
    using: string,
    entry: { share: "tenant" | "row"; permissions: string[] },
    table?: string,
  ) => {
    const { snapshot, name } = withSelect(using);

    return findings(
      "BS428",
      {
        auth: {
          authorization: withProvider({ tables: { [table ?? name]: entry } }),
        },
        blocks: ["memberships", "permissions"],
      },
      { snapshot },
    );
  };

  it("is silent for a tenant table pinned to the tenant on its listed key", async () => {
    expect(
      await run(PINNED, { share: "tenant", permissions: ["customer.read"] }),
    ).toEqual([]);
  });

  it("reports a tenant table whose policy filters by the caller", async () => {
    const [finding] = await run(`${PINNED} and owner_id = auth.uid()`, {
      share: "tenant",
      permissions: ["customer.read"],
    });

    expect(finding?.severity).toBe("error");
    expect(finding?.message).toContain(
      'policy "members read" filters by the caller',
    );
  });

  it("accepts the same policy declared row", async () => {
    expect(
      await run(`${PINNED} and owner_id = auth.uid()`, {
        share: "row",
        permissions: ["customer.read"],
      }),
    ).toEqual([]);
  });

  it("does not take a tenant id set helper as the tenant pin", async () => {
    const using =
      "organization_id in (select acl.tenant_ids_with('customer.read'))";

    const { snapshot, name } = withSelect(using);

    const found = await findings(
      "BS428",
      {
        auth: {
          authorization: withProvider({
            tables: {
              [name]: { share: "tenant", permissions: ["customer.read"] },
            },
            tenantIdSets: {
              "acl.tenant_ids_with": { args: "text", idType: "uuid" },
            },
          }),
        },
        blocks: ["memberships", "permissions"],
      },
      { snapshot },
    );

    expect(found[0]?.message).toContain(
      "don't pin organization_id to a tenant the caller acts in",
    );
  });

  it("reports permissions the policies don't check and a missing table", async () => {
    const [differs] = await run(PINNED, {
      share: "tenant",
      permissions: ["invoice.read"],
    });

    expect(differs?.message).toContain("select policies check [customer.read]");

    const [missing] = await run(
      PINNED,
      { share: "tenant", permissions: ["customer.read"] },
      "no_such_table",
    );

    expect(missing?.message).toContain("the database has no such table");
  });
});

describe("BS430", () => {
  const PINNED =
    "organization_id in (select authz.ids_organization('customer.read'))";

  type Fixture = Partial<CatalogFunction> & { readonly source: string };

  const fnOf = (fixture: Fixture): CatalogFunction => {
    const { source: _source, ...rest } = fixture;

    return {
      schema: "public",
      name: "customer_payload",
      signature: "",
      args: [],
      returnsTable: null,
      returns: "jsonb",
      returnsRelation: null,
      returnsSet: false,
      volatility: "stable",
      securityDefiner: false,
      language: "sql",
      searchPath: null,
      ...rest,
    };
  };

  const withFunction = (
    fn: Fixture,
    helpers: readonly Fixture[] = [],
  ): { snapshot: Snapshot; table: string } => {
    const { source, ...rest } = fn;

    const copy = structuredClone(toCatalog(base)) as {
      -readonly [K in keyof Catalog]: Catalog[K];
    };

    const [first] = copy.tables;
    copy.tables = [
      {
        ...first!,
        rls: true,
        policies: [
          {
            name: "members read",
            command: "select",
            roles: ["authenticated"],
            permissive: true,
            using: PINNED,
            check: null,
          },
        ],
      },
      ...copy.tables.slice(1),
    ];
    copy.functions = [
      ...copy.functions,
      fnOf({ source, ...rest }),
      ...helpers.map(fnOf),
    ];

    const snapshot = fromCatalog(copy);

    return {
      snapshot: {
        ...snapshot,
        extras: {
          ...snapshot.extras,
          functionSources: Object.fromEntries([
            ["public.customer_payload", source],
            ...helpers.map((helper) => [
              `${helper.schema ?? "public"}.${helper.name ?? ""}`,
              helper.source,
            ]),
          ]),
        },
      },
      table: first!.name,
    };
  };

  const run = async (
    fn: Fixture,
    tables?: (table: string) => string[],
    {
      helpers = [],
      provider = {},
      permissions = ["customer.read"],
    }: {
      readonly helpers?: readonly Fixture[];
      readonly provider?: Partial<AuthorizationProvider>;
      readonly permissions?: readonly string[];
    } = {},
  ) => {
    const { snapshot, table } = withFunction(fn, helpers);

    return findings(
      "BS430",
      {
        auth: {
          authorization: withProvider({
            tables: {
              [table]: { share: "tenant", permissions: ["customer.read"] },
            },
            ...provider,
            sharedFunctions: {
              customer_payload: {
                tables: tables?.(table) ?? [table],
                permissions: [...permissions],
              },
              ...provider.sharedFunctions,
            },
          }),
        },
        blocks: ["memberships", "permissions"],
      },
      { snapshot },
    );
  };

  const schemaOf = (table: string): string =>
    toCatalog(base).tables.find((entry) => entry.name === table)!.schema;

  const reads = (table: string): string =>
    `select coalesce(jsonb_agg(c), '[]') from ${schemaOf(table)}.${table} c`;

  it("is silent for a stable security invoker sql function over its tables", async () => {
    const { table } = withFunction({ source: "" });

    expect(await run({ source: reads(table) })).toEqual([]);
  });

  it("reports security definer, plpgsql and volatile functions", async () => {
    const { table } = withFunction({ source: "" });

    const [definer] = await run({
      source: reads(table),
      securityDefiner: true,
    });

    const [plpgsql] = await run({ source: "begin end", language: "plpgsql" });

    const [volatile] = await run({
      source: reads(table),
      volatility: "volatile",
    });

    expect(definer?.severity).toBe("error");
    expect(definer?.message).toContain("security definer");
    expect(plpgsql?.message).toContain("plpgsql");
    expect(volatile?.message).toContain("volatile");
  });

  it("reports a body that reads the caller or a table it doesn't list", async () => {
    const { table } = withFunction({ source: "" });

    const [caller] = await run({
      source: `${reads(table)} where c.owner_id = auth.uid()`,
    });

    const [role] = await run({
      source: `select current_user::text from ${schemaOf(table)}.${table}`,
    });

    const [outside] = await run({
      source: `${reads(table)} join public.unlisted u on true`,
    });

    expect(caller?.message).toContain("auth.uid");
    expect(role?.message).toContain("current_user");
    expect(outside?.message).toContain("public.unlisted");
  });

  it("allows current_date and a CTE", async () => {
    const { table } = withFunction({ source: "" });

    expect(
      await run({
        source: `with recent as (select * from ${schemaOf(table)}.${table}) select count(*) from recent where current_date > '2000-01-01'`,
      }),
    ).toEqual([]);
  });

  it("reports a table the provider doesn't share per tenant and a missing function", async () => {
    const { table } = withFunction({ source: "" });

    const listed = await run({ source: reads(table) }, () => [
      table,
      "no_such_table",
    ]);

    expect(listed.map((finding) => finding.message)).toEqual([
      expect.stringContaining("no such table"),
      expect.stringContaining("don't share per tenant"),
    ]);

    const missing = await findings("BS430", {
      auth: {
        authorization: withProvider({
          sharedFunctions: { "api.gone": { tables: [], permissions: [] } },
        }),
      },
      blocks: ["memberships", "permissions"],
    });

    expect(missing[0]?.message).toContain("no such function");
  });

  it("reports every reason in one finding", async () => {
    const { table } = withFunction({ source: "" });

    const all = await run({
      source: `${reads(table)} where current_setting('request.jwt.claims', true) is not null`,
      securityDefiner: true,
      volatility: "volatile",
    });

    expect(all).toHaveLength(1);
    expect(all[0]?.message).toContain("(1) it is security definer");
    expect(all[0]?.message).toContain("(2) it is volatile");
    expect(all[0]?.message).toContain(
      "(3) it calls current_setting, which reads the caller's settings and claims",
    );
  });

  it("matches a called function on its schema, not its bare name", async () => {
    const { table } = withFunction({ source: "" });

    const helper = { schema: "private", name: "helper", source: "select 1" };

    const [found] = await run(
      { source: `${reads(table)} where private.helper() = 1` },
      undefined,
      {
        helpers: [helper, { ...helper, schema: "public" }],
        provider: {
          sharedFunctions: {
            "public.helper": { tables: [table], permissions: [] },
          },
        },
      },
    );

    expect(found?.message).toContain(
      "it calls private.helper, which sharedFunctions doesn't list (it passes on its own, so listing it is enough)",
    );
  });

  it("names the reasons of a called function that can't be shared", async () => {
    const { table } = withFunction({ source: "" });

    const [found] = await run(
      { source: `${reads(table)} where public.flags() is not null` },
      undefined,
      {
        helpers: [{ name: "flags", source: "begin end", language: "plpgsql" }],
      },
    );

    expect(found?.message).toContain(
      "it calls public.flags, which sharedFunctions doesn't list and which can't be shared either: it is written in plpgsql",
    );
  });

  it("accepts a permission filter with a literal key that its permissions list", async () => {
    const { table } = withFunction({ source: "" });

    const filtered = `${reads(table)} where c.id in (select app_auth.allowed_ids('customer.export'))`;

    const provider = {
      permissionFilters: { "app_auth.allowed_ids": { keyArgument: 0 } },
    };

    expect(
      await run({ source: filtered }, undefined, {
        provider,
        permissions: ["customer.read", "customer.export"],
      }),
    ).toEqual([]);

    const [unlisted] = await run({ source: filtered }, undefined, { provider });

    expect(unlisted?.message).toContain(
      "it filters by the permission customer.export, which its permissions don't list",
    );

    const [computed] = await run(
      {
        source: `${reads(table)} where c.id in (select app_auth.allowed_ids(c.kind))`,
      },
      undefined,
      { provider },
    );

    expect(computed?.message).toContain("isn't a string literal");
  });

  it("refuses a shares.functions entry that calls a tenant id set helper", async () => {
    const { table: named } = withFunction({ source: "" });

    const { snapshot, table } = withFunction({
      source: `${reads(named)} where c.organization_id in (select acl.tenant_ids_with('customer.read'))`,
    });

    const withHelper = (
      declared: Pick<
        AuthorizationProvider,
        "tenantIdSets" | "permissionFilters"
      >,
    ) =>
      findings(
        "BS430",
        {
          auth: {
            authorization: withProvider({
              tables: {
                [table]: { share: "tenant", permissions: ["customer.read"] },
              },
              ...declared,
            }),
          },
          shares: {
            functions: {
              customer_payload: {
                tables: [table],
                permissions: ["customer.read"],
              },
            },
          },
          blocks: ["memberships", "permissions"],
        },
        { snapshot },
      );

    const found = await withHelper({
      tenantIdSets: { "acl.tenant_ids_with": { args: "text", idType: "uuid" } },
    });

    expect(found).toHaveLength(1);
    expect(found[0]?.message).toContain("acl.tenant_ids_with");

    // The same helper declared as a permission filter is admitted, so the
    // refusal above comes from tenantIdSets not counting.
    expect(
      await withHelper({
        permissionFilters: { "acl.tenant_ids_with": { keyArgument: 0 } },
      }),
    ).toEqual([]);
  });

  it("checks the tenant argument of a permission filter that takes one", async () => {
    const { table } = withFunction({ source: "" });

    const provider = {
      permissionFilters: {
        "app_auth.tenant_has": { keyArgument: 0, tenantArgument: 1 },
      },
    };

    const tenantArg = {
      name: "p_organization_id",
      udt: "uuid",
      isArray: false,
      hasDefault: false,
    };

    const withTenant = (argument: string, args = [tenantArg]) =>
      run(
        {
          source: `${reads(table)} where app_auth.tenant_has('customer.read', ${argument})`,
          args,
        },
        undefined,
        { provider },
      );

    expect(await withTenant("p_organization_id")).toEqual([]);
    expect(await withTenant("$1")).toEqual([]);
    expect(await withTenant("customer_payload.p_organization_id")).toEqual([]);
    expect(await withTenant("p_organization_id::uuid")).toEqual([]);

    const other = { ...tenantArg, name: "p_other" };
    const [another] = await withTenant("p_other", [tenantArg, other]);

    expect(another?.message).toContain(
      "it calls app_auth.tenant_has with a tenant (argument 2) that isn't this function's tenant: it is the parameter p_other, and the tenant parameter of customer_payload is p_organization_id",
    );

    const [literal] = await withTenant(
      "'00000000-0000-0000-0000-000000000000'",
    );

    expect(literal?.message).toContain("(argument 2)");
    expect(literal?.message).toContain("it is a literal");

    const [column] = await withTenant("c.organization_id");

    expect(column?.message).toContain("it is the column c.organization_id");

    const [subquery] = await withTenant(
      "(select organization_id from public.orgs limit 1)",
    );

    expect(subquery?.message).toContain("it is a subquery");

    const [bare] = await withTenant("organization_id", [
      { ...tenantArg, name: "organization_id" },
    ]);

    expect(bare?.message).toContain(
      "organization_id could also name a column, which wins over a parameter in SQL. Write customer_payload.organization_id or $1",
    );

    const [none] = await withTenant("$1", [other]);

    expect(none?.message).toContain(
      "customer_payload has no tenant parameter (p_organization_id, _organization_id, organization_id)",
    );
  });

  it("checks a tenant a nested function forwards to a permission filter", async () => {
    const { table } = withFunction({ source: "" });

    const tenantArg = {
      name: "p_organization_id",
      udt: "uuid",
      isArray: false,
      hasDefault: false,
    };

    const inner = {
      name: "customer_ids",
      args: [tenantArg],
      source: `select c.id from ${schemaOf(table)}.${table} c where app_auth.tenant_has('customer.read', $1)`,
    };

    const options = (source: string) =>
      [
        { source, args: [tenantArg] },
        undefined,
        {
          helpers: [inner],
          provider: {
            permissionFilters: {
              "app_auth.tenant_has": { keyArgument: 0, tenantArgument: 1 },
            },
            sharedFunctions: {
              customer_ids: { tables: [table], permissions: ["customer.read"] },
            },
          },
        },
      ] as const;

    const passes = await run(
      ...options(
        `${reads(table)} where c.id in (select public.customer_ids(p_organization_id))`,
      ),
    );

    expect(passes).toEqual([]);

    const fails = await run(
      ...options(
        `${reads(table)} where c.id in (select public.customer_ids(c.organization_id))`,
      ),
    );

    expect(
      fails.find((found) =>
        found.message.includes("declares public.customer_payload"),
      )?.message,
    ).toContain(
      "it calls public.customer_ids with a tenant (argument 1) that isn't this function's tenant: it is the column c.organization_id",
    );
  });

  it("accepts an array of literal keys at a permission filter's key argument", async () => {
    const { table } = withFunction({ source: "" });

    const provider = {
      permissionFilters: {
        "app_auth.permission_keys_active": { keyArgument: 0 },
      },
    };

    const withKeys = (keys: string, permissions = ["customer.read"]) =>
      run(
        {
          source: `${reads(table)} where 'customer.read' = any(app_auth.permission_keys_active(${keys}))`,
        },
        undefined,
        { provider, permissions },
      );

    expect(await withKeys("array['customer.read']")).toEqual([]);
    expect(await withKeys("array['customer.read']::text[]")).toEqual([]);
    expect(await withKeys("'{customer.read}'::text[]")).toEqual([]);
    expect(
      await withKeys(`'{customer.read,"customer.export"}'::text[]`, [
        "customer.read",
        "customer.export",
      ]),
    ).toEqual([]);

    const [unlisted] = await withKeys(
      "array['customer.read', 'customer.export']",
    );

    expect(unlisted?.message).toContain(
      "it filters by the permission customer.export, which its permissions don't list",
    );

    const [unlistedText] = await withKeys(
      "'{customer.read,customer.export}'::text[]",
    );

    expect(unlistedText?.message).toContain(
      "it filters by the permission customer.export",
    );

    const [computed] = await withKeys("array['customer.read', c.kind]");

    expect(computed?.message).toContain(
      "with a permission key (argument 1) that isn't a string literal or an array of string literals",
    );

    const [nulls] = await withKeys("'{customer.read,NULL}'::text[]");

    expect(nulls?.message).toContain("isn't a string literal");
  });

  it("refuses a call into a schema doctor didn't read", async () => {
    const { table } = withFunction({ source: "" });

    const [found] = await run({
      source: `${reads(table)} where c.id in (select other.allowed_ids('customer.read'))`,
    });

    expect(found?.message).toContain(
      "it calls other.allowed_ids, which isn't in the schemas doctor read",
    );
  });

  it("admits a better_supabase helper that passes and names one that doesn't", async () => {
    const { table } = withFunction({ source: "" });

    const pure = {
      schema: "better_supabase",
      name: "pure_helper",
      source: "select $1",
    };

    const caller = {
      schema: "better_supabase",
      name: "caller_helper",
      source: "select better_supabase.is_service_role()",
    };

    const role = {
      schema: "better_supabase",
      name: "is_service_role",
      source: "select current_setting('role') = 'service_role'",
    };

    expect(
      await run(
        { source: `${reads(table)} where better_supabase.pure_helper(1) = 1` },
        undefined,
        { helpers: [pure] },
      ),
    ).toEqual([]);

    const [found] = await run(
      { source: `${reads(table)} where better_supabase.caller_helper()` },
      undefined,
      { helpers: [caller, role] },
    );

    expect(found?.message).toContain(
      "it calls better_supabase.caller_helper, which a shared function can't call",
    );
  });
});
