import type { SupabaseClient } from "@supabase/supabase-js";

import { expectTypeOf, test } from "vitest";

import type { ResolvedConfig } from "../../src/config/index.ts";
import type {
  AuthorizationHooks,
  AuthorizationProvider,
  AuthorizationTokenHook,
  Authorizer,
  ContractApiVersion,
} from "../../src/contract/index.ts";
import type { VersionStore } from "../../src/server/index.ts";

import { permissionsShareKey } from "../../src/blocks/permissions/index.ts";
import {
  isTruncated,
  MEMBERSHIPS_CLAIM,
  PERMISSIONS_CLAIM,
} from "../../src/claims/index.ts";
import { defineConfig, resolveConfig } from "../../src/config/index.ts";
import { createSupabase, defineSchema } from "../../src/index.ts";
import { createPostgres } from "../../src/postgres/index.ts";
import {
  createServer,
  createVersionCache,
  defineAuthorizationHooks,
  entityPlanHooks,
  providerReads,
  subscribeAuthzVersions,
} from "../../src/server/index.ts";
import { blockTables } from "../../src/sql/index.ts";
import { defineBucket } from "../../src/storage/index.ts";
import {
  testAuthorizationHooks,
  testAuthorizationProvider,
} from "../../src/testing/index.ts";

test("authorization-providers.mdx provider example compiles", () => {
  const apiVersion: ContractApiVersion = 1;

  const tokenHook: AuthorizationTokenHook = {
    function: "authz.access_token_hook",
    ownedClaims: ["memberships", "permissions"],
    truncatedClaim: "claims_truncated",
    budget: { bytes: 3072, claims: ["memberships", "permissions"] },
  };

  const provider: AuthorizationProvider = {
    apiVersion,
    name: "your-authorization-package",
    scopes: [
      { name: "organization", idType: "uuid" },
      { name: "environment", idType: "uuid", parent: "organization" },
    ],
    tenantScope: "organization",
    functions: {
      idsWith: "authz.{scope}_ids_with({permission})",
      isPlatform: "authz.is_platform({permission})",
      memberIds: "authz.member_{scope}_ids()",
      canAssign: "authz.can_assign({role}, {tenant}::text)",
      isApprover:
        "authz.is_approver({kind}, {subject}, {tenant}::text, {requester})",
      portalSubjects: "authz.guest_records({action})",
      portalParties: "authz.guest_parties()",
      tenantsWithPlan: "authz.tenants_with_plan({plan})",
    },
    requires: [
      {
        function: "authz.organization_ids_with",
        args: "text",
        role: "authenticated",
      },
      { function: "authz.is_platform", args: "text", role: "authenticated" },
      { function: "authz.member_organization_ids", role: "authenticated" },
      {
        function: "authz.can_assign",
        args: "text, text",
        role: "authenticated",
      },
    ],
    tokenHook,
    delegation: {
      scopes: {
        "invoices:read": ["invoices.read"],
        "invoices:write": ["invoices.read", "invoices.update"],
      },
    },
    operations: {
      "mcp.tool.search_invoices": { permission: "invoices.read" },
      "ai.tool.refund": {
        permission: "invoices.refund",
        meta: { risk: "high", effects: ["write", "external"] },
      },
    },
    versions: { function: "authz.user_version" },
    tables: {
      "public.customers": { share: "tenant", permissions: ["customer.read"] },
      "public.notes": { share: "row", permissions: ["customer.read"] },
    },
    sharedFunctions: {
      "api.customer_payload": {
        tables: ["customers", "customer_contacts"],
        permissions: ["crm.read"],
      },
    },
    permissionFilters: {
      "app_auth.allowed_org_ids": { keyArgument: 0 },
      "app_auth.tenant_has": { keyArgument: 0, tenantArgument: 1 },
    },
    tenantIdSets: { "authz.tenant_ids_with": { args: "text", idType: "uuid" } },
    fieldWrites: { "public.orders": { columns: ["status", "total"] } },
    fieldViews: {
      "public.orders": {
        view: "public.orders_visible",
        fieldsColumn: "_fields",
      },
    },
    readLogged: {
      "public.records": {
        function: "authz.read_records",
        permission: "records.read",
      },
    },
  };

  const config = defineConfig({
    auth: { authorization: provider },
    blocks: ["permissions", "organizations"],
  });

  const resolved: ResolvedConfig = resolveConfig(config, process.cwd());
  const tables = blockTables(resolved);

  expectTypeOf(tables.memberships?.table).toEqualTypeOf<string | undefined>();

  const complete = (claims: Record<string, unknown>): boolean =>
    !isTruncated(claims, PERMISSIONS_CLAIM, { marker: "claims_truncated" }) &&
    claims[MEMBERSHIPS_CLAIM] !== undefined;

  expectTypeOf(complete).returns.toEqualTypeOf<boolean>();

  const documents = defineBucket({
    id: "documents",
    path: "{organizationId}/{documentId}/{name}",
    policy: {
      access: { read: "documents.browse", write: "documents.write" },
      scope: "organization",
      sql: "provider",
    },
  });

  expectTypeOf(documents.id).toEqualTypeOf<"documents">();

  const hooks: AuthorizationHooks = defineAuthorizationHooks({
    apiVersion: 1,
    name: "your-provider",
    shareKey: permissionsShareKey(),
    sessionTags: (userId) => [`my-provider:${userId}`],
  });

  const schema = defineSchema({
    version: 1,
    casing: "camel",
    tables: {},
    functions: {},
    enums: {},
  });

  const app = createSupabase(schema).use(providerReads(provider));

  const store: VersionStore = {
    get: async () => undefined,
    set: async () => {},
    delete: async () => {},
  };

  const versions = createVersionCache({
    maxStaleMs: 60_000,
    maxEntries: 5000,
    store,
  });

  const bsb = createServer(app, { authorization: hooks, versions });

  expectTypeOf(bsb).not.toBeNever();
  expectTypeOf<Authorizer>().not.toBeNever();
  expectTypeOf(subscribeAuthzVersions).toBeFunction();
  expectTypeOf(entityPlanHooks).toBeFunction();
  expectTypeOf(createPostgres).toBeFunction();
  expectTypeOf(testAuthorizationProvider).toBeFunction();
  expectTypeOf(testAuthorizationHooks).toBeFunction();
  expectTypeOf<SupabaseClient>().not.toBeNever();
});
