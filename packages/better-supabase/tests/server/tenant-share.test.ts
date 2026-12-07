import { describe, expect, it } from "vitest";

import type { AuthorizerRuntime } from "../../src/core/authorizer.ts";
import type { SchemaMeta } from "../../src/schema/types.ts";

import { requestMemo } from "../../src/core/authorizer.ts";
import { defineAuthorizationHooks } from "../../src/core/contracts/authorization-hooks.ts";
import { tenantShareFor } from "../../src/server/tenant-share.ts";

const meta: SchemaMeta = {
  version: 1,
  casing: "camel",
  enums: {},
  tables: {
    projects: {
      key: "projects",
      kind: "table",
      name: "projects",
      schema: "public",
      primaryKey: ["id"],
      uniqueKeys: {},
      columns: {},
      relations: {},
      flags: {},
      share: { kind: "tenant", permissions: ["projects.read"] },
    },
  },
  functions: {},
};

describe("tenantShareFor", () => {
  it("passes versions, memo and sessionKey from ctx.db.$context to shareKey", async () => {
    const seen: (AuthorizerRuntime | undefined)[] = [];
    const versions = { evict: () => undefined };
    const memo = requestMemo();

    const hooks = defineAuthorizationHooks({
      apiVersion: 1,
      name: "test",
      shareKey: (_authorizer, _permissions, request) => {
        seen.push(request.runtime);

        return "grant_1";
      },
    });

    const share = tenantShareFor({
      meta,
      hooks,
      authorizer: undefined,
      versions,
    });

    const withSession = await share(
      {
        db: {
          $context: {
            actor: { kind: "user", id: "u1" },
            sessionKey: "u1:sess-1:4",
          },
        },
        memo,
      },
      ["projects"],
      "org_1",
    );

    expect(withSession).toEqual({ kind: "shared", key: "org_1:grant_1" });

    const withoutSession = await share(
      { db: { $context: { actor: { kind: "service", id: "key_1" } } } },
      ["projects"],
      "org_1",
    );

    expect(withoutSession).toEqual({ kind: "shared", key: "org_1:grant_1" });
    expect(seen).toEqual([
      { versions, memo, sessionKey: "u1:sess-1:4" },
      { versions },
    ]);
  });
});
