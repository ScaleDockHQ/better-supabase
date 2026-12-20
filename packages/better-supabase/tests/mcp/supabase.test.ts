import {
  Client,
  StreamableHTTPClientTransport,
} from "@modelcontextprotocol/client";
import { CURRENT_FEATURE_GROUPS } from "@supabase/mcp-server-supabase";
import { describe, expect, it, vi } from "vitest";

import type { SupabaseMcpModule } from "../../src/core/supabase-mcp.ts";
import type { CredentialProvider } from "../../src/credentials/provider.ts";

import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import {
  DEFAULT_SUPABASE_MCP_FEATURES,
  getSupabaseMcp,
  getSupabaseMcpPlatform,
} from "../../src/core/supabase-mcp.ts";
import { createMcpAuth, supabaseMcpHandler } from "../../src/mcp/sdk/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const ADMIN = "11111111-1111-4111-8111-111111111111";
const MEMBER = "22222222-2222-4222-8222-222222222222";
const ENDPOINT = "https://ops.test/mcp";
const signer = await createTestSigner();

const auth = createMcpAuth(createSupabase(schema), {
  env,
  auth: { jwks: signer.jwks },
  resource: ENDPOINT,
});

const REF = { provider: "test", key: "supabase-management" };

function credentials(token: string | null) {
  const getToken = vi.fn(() =>
    AsyncResult.from(() =>
      Promise.resolve(
        token === null
          ? err(dbError("forbidden", "No Management API token"))
          : ok({ token, headers: { authorization: `Bearer ${token}` } }),
      ),
    ),
  );

  const provider: CredentialProvider = {
    apiVersion: 1,
    name: "test",
    getToken,
    capabilities: () => ({
      userSubjects: false,
      authorization: false,
      revoke: false,
      inbound: false,
    }),
    revoke: () => AsyncResult.from(() => Promise.resolve(ok(false))),
  };

  return { provider, getToken };
}

function setup(token: string | null = "sbp_test") {
  const tokens: string[] = [];
  const closed = vi.fn();
  const { provider, getToken } = credentials(token);

  const app = supabaseMcpHandler(
    auth,
    {
      credentials: provider,
      credentialRef: REF,
      projectRef: "abcdefghijklmnopqrst",
      features: ["database", "docs"],
      authorize: (user) => user.user.id === ADMIN,
    },
    {
      server: async (): Promise<SupabaseMcpModule> => {
        const real = await getSupabaseMcp();

        return {
          ...real,
          createSupabaseMcpHandler: (options) => {
            const handler = real.createSupabaseMcpHandler(options);

            return {
              fetch: (request, init) => handler.fetch(request, init),
              close: async () => {
                closed();
                await handler.close();
              },
            };
          },
        };
      },
      platform: async () => {
        const real = await getSupabaseMcpPlatform();

        return {
          createSupabaseApiPlatform: (options) => {
            tokens.push(options.accessToken);

            return real.createSupabaseApiPlatform(options);
          },
        };
      },
    },
  );

  return { app, tokens, closed, getToken };
}

const connect = async (
  app: (request: Request) => Promise<Response>,
  token: string,
) => {
  const client = new Client(
    { name: "test", version: "1.0.0" },
    { versionNegotiation: { mode: "auto" } },
  );

  await client.connect(
    new StreamableHTTPClientTransport(new URL(ENDPOINT), {
      requestInit: { headers: { authorization: `Bearer ${token}` } },
      fetch: (url, init) => app(new Request(url, init)),
    }),
  );

  return client;
};

describe("supabaseMcpHandler", () => {
  it("serves the project's read-only tools to an authorized caller", async () => {
    const { app, tokens, closed, getToken } = setup();

    const client = await connect(
      app,
      await signer.sign({ sub: ADMIN, role: "authenticated" }),
    );

    const { tools } = await client.listTools();

    expect(tools.map((tool) => tool.name).toSorted()).toEqual([
      "execute_sql",
      "list_extensions",
      "list_migrations",
      "list_tables",
      "search_docs",
    ]);

    await client.close();

    expect(tokens.every((token) => token === "sbp_test")).toBe(true);
    expect(getToken).toHaveBeenCalledWith(REF, { subject: { type: "app" } });

    await vi.waitFor(() => {
      expect(closed).toHaveBeenCalledWith();
    });
  });

  it("refuses a caller authorize turns down, before reading the token", async () => {
    const { app, getToken } = setup();

    const response = await app(
      new Request(ENDPOINT, {
        method: "POST",
        headers: {
          authorization: `Bearer ${await signer.sign({ sub: MEMBER, role: "authenticated" })}`,
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }),
      }),
    );

    expect(response.status).toBe(403);
    expect(getToken).not.toHaveBeenCalled();
  });

  it("challenges a request without a bearer token", async () => {
    const { app } = setup();
    const response = await app(new Request(ENDPOINT, { method: "POST" }));

    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toContain(
      "resource_metadata=",
    );
  });

  it("answers the credential provider's error", async () => {
    const { app } = setup(null);

    const response = await app(
      new Request(ENDPOINT, {
        method: "POST",
        headers: {
          authorization: `Bearer ${await signer.sign({ sub: ADMIN, role: "authenticated" })}`,
        },
      }),
    );

    expect(response.status).toBe(403);
    expect(await response.json()).toMatchObject({
      detail: "No Management API token",
    });
  });

  it("lists the default feature groups when features is unset", async () => {
    const seen: (readonly string[] | undefined)[] = [];
    const { provider } = credentials("sbp_test");

    const app = supabaseMcpHandler(
      auth,
      {
        credentials: provider,
        credentialRef: REF,
        projectRef: "abcdefghijklmnopqrst",
        authorize: () => true,
      },
      {
        server: async () => {
          const real = await getSupabaseMcp();

          return {
            ...real,
            createSupabaseMcpHandler: (options) => {
              seen.push(options.features);

              return real.createSupabaseMcpHandler(options);
            },
          };
        },
      },
    );

    const client = await connect(
      app,
      await signer.sign({ sub: ADMIN, role: "authenticated" }),
    );

    await client.listTools();
    await client.close();

    expect(seen[0]).toEqual(["database", "debugging", "docs"]);
  });

  /**
   * Runs `query` through a writable handler for a client that declines every
   * form, and returns what it was asked and what reached the database. The
   * confirmation is the server's own option, which supabaseMcpHandler leaves
   * off, so the loader turns it on.
   */
  const declined = async (query: string, confirmation: boolean) => {
    const executed: string[] = [];
    const prompts: string[] = [];
    const { provider } = credentials("sbp_test");

    const app = supabaseMcpHandler(
      auth,
      {
        credentials: provider,
        credentialRef: REF,
        projectRef: "abcdefghijklmnopqrst",
        readOnly: false,
        features: ["database"],
        authorize: () => true,
      },
      {
        server: async () => {
          const real = await getSupabaseMcp();

          const elicitation = {
            requestState: { key: "k".repeat(32), principal: ADMIN },
            confirmation: { enabledTools: ["execute_sql"] },
          };

          return {
            ...real,
            createSupabaseMcpHandler: (options) =>
              real.createSupabaseMcpHandler({
                ...options,
                ...(confirmation ? { elicitation } : {}),
              }),
          };
        },
        platform: async () => ({
          createSupabaseApiPlatform: () => ({
            database: {
              executeSql: (_project: string, options: { query: string }) => {
                executed.push(options.query);

                return Promise.resolve([]);
              },
            },
          }),
        }),
      },
    );

    const client = new Client(
      { name: "test", version: "1.0.0" },
      {
        versionNegotiation: { mode: "auto" },
        capabilities: { elicitation: { form: {} } },
      },
    );

    client.setRequestHandler("elicitation/create", (request) => {
      prompts.push(request.params.message);

      return { action: "decline" as const };
    });

    const token = await signer.sign({ sub: ADMIN, role: "authenticated" });

    await client.connect(
      new StreamableHTTPClientTransport(new URL(ENDPOINT), {
        requestInit: { headers: { authorization: `Bearer ${token}` } },
        fetch: (url, init) => app(new Request(url, init)),
      }),
    );

    await client.callTool({ name: "execute_sql", arguments: { query } });
    await client.close();

    return { executed, prompts };
  };

  // supabase/mcp#637, fixed in 0.22.0, which the peer range starts at.
  it.each([
    'truncate"notes"',
    'update "Notes"set body = null',
    'alter table"notes"drop column"body"',
  ])("asks before %s once the server's confirmation is on", async (query) => {
    const { executed, prompts } = await declined(query, true);

    expect(prompts).toHaveLength(1);
    expect(executed).toEqual([]);
  });

  // supabase/mcp#532, open on 0.22.0. When this fails, upstream classifies
  // MERGE; update the docs page and the upstream issues table.
  it("runs a MERGE that deletes without asking", async () => {
    const query =
      "merge into notes n using old o on n.id = o.id when matched then delete";

    expect(await declined(query, true)).toEqual({
      executed: [query],
      prompts: [],
    });
  });

  it("runs a DROP without asking while the confirmation is off", async () => {
    expect(await declined("drop table notes", false)).toEqual({
      executed: ["drop table notes"],
      prompts: [],
    });
  });

  // Documents an upstream gap (supabase/mcp#351, open on 0.22.0): the branch
  // tools take a caller's branch_id and never check that it belongs to the
  // scoped project. When this fails, upstream confines them; update the
  // readOnly doc comment and the docs page.
  it("does not confine branch tools to projectRef when readOnly is false", async () => {
    const deleted: string[] = [];
    const { provider } = credentials("sbp_test");

    const branching = {
      listBranches: () => Promise.resolve([]),
      createBranch: () => Promise.reject(new Error("not used")),
      deleteBranch: (branchId: string) => {
        deleted.push(branchId);

        return Promise.resolve();
      },
      mergeBranch: () => Promise.resolve(),
      resetBranch: () => Promise.resolve(),
      rebaseBranch: () => Promise.resolve(),
    };

    const app = supabaseMcpHandler(
      auth,
      {
        credentials: provider,
        credentialRef: REF,
        projectRef: "abcdefghijklmnopqrst",
        readOnly: false,
        features: ["branching"],
        authorize: () => true,
      },
      {
        platform: async () => ({
          createSupabaseApiPlatform: () => ({ branching }),
        }),
      },
    );

    const client = await connect(
      app,
      await signer.sign({ sub: ADMIN, role: "authenticated" }),
    );

    const result = await client.callTool({
      name: "delete_branch",
      arguments: { branch_id: "branch-of-another-project" },
    });

    await client.close();

    expect(result.isError).not.toBe(true);
    expect(deleted).toEqual(["branch-of-another-project"]);
  });
});

describe("DEFAULT_SUPABASE_MCP_FEATURES", () => {
  it("names only feature groups the installed server offers", () => {
    const offered: readonly string[] = CURRENT_FEATURE_GROUPS;

    expect(
      DEFAULT_SUPABASE_MCP_FEATURES.filter((group) => !offered.includes(group)),
    ).toStrictEqual([]);
  });
});
