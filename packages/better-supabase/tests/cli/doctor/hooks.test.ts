import { describe, expect, it } from "vitest";

import type { LiveDatabase } from "../../../src/cli/doctor/live.ts";
import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type {
  ExtrasHookFunction,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import {
  hookGrantBlock,
  hookGrantProblems,
} from "../../../src/cli/doctor/hooks.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import {
  parseToml,
  makeSupabaseConfig,
  supabaseConfigFromText,
} from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import {
  stubProvider,
  withProvider,
} from "../../fixtures/authorization-provider.ts";
import { primeFiles } from "../../helpers/prime-statements.ts";
import { snapshotFixture as fixture } from "../fixtures/library.ts";

const fixtureSnapshot = await parseSnapshot(fixture);

// The fixture's own hook writes user_role; each test adds the hook it needs.
const base: Snapshot = {
  ...fixtureSnapshot,
  extras: { ...fixtureSnapshot.extras, hooks: [] },
};

const HOOK_TOML = `[auth.hook.custom_access_token]
enabled = true
uri = "pg-functions://postgres/rbac/custom_access_token_hook"
`;

const hookFn = (
  overrides: Partial<ExtrasHookFunction> = {},
): ExtrasHookFunction => ({
  schema: "rbac",
  name: "custom_access_token_hook",
  signature: "event jsonb",
  language: "plpgsql",
  volatility: "stable",
  securityDefiner: false,
  settings: { search_path: "" },
  execute: ["supabase_auth_admin"],
  publicExecute: false,
  schemaUsage: ["supabase_auth_admin"],
  ...overrides,
});

const withHook = (functions: ExtrasHookFunction[]): Snapshot => ({
  ...base,
  extras: {
    ...base.extras,
    hooks: [
      {
        hook: "custom_access_token",
        schema: "rbac",
        name: "custom_access_token_hook",
        functions,
      },
    ],
  },
});

function context(
  snapshot: Snapshot,
  extra: Partial<DoctorContext> = {},
): DoctorContext {
  return {
    config: resolveConfig({}, "/project"),
    snapshot,
    configToml: supabaseConfigFromText(HOOK_TOML),
    envFiles: [],
    gitignore: "",
    sources: [],
    ...extra,
  };
}

const OWN_HOOK = resolveConfig(
  {
    auth: {
      authorization: withProvider({
        tokenHook: {
          ...stubProvider.tokenHook,
          function: "rbac.custom_access_token_hook",
        },
      }),
    },
  },
  "/project",
);

const only = (code: string) => RULES.filter((rule) => rule.code === code);
const ungranted = hookFn({ execute: ["anon"], schemaUsage: [] });

describe("hookGrantBlock", () => {
  it("points the provider's own hook at its grants command", () => {
    const problems = hookGrantProblems(
      context(withHook([ungranted]), { config: OWN_HOOK }),
    );

    expect(problems.map((problem) => problem.fix)).toEqual([
      {
        kind: "provider",
        name: "the authorization provider (stub)",
        command: "authz hook grants",
      },
    ]);
    expect(hookGrantBlock(problems, "migra").split("\n").slice(2)).toEqual([
      "",
      "-- rbac.custom_access_token_hook(event jsonb) ([auth.hook.custom_access_token]) is the hook of the authorization provider (stub): authz hook grants",
    ]);
  });

  it("points at a grants migration the database has not applied", async () => {
    const path = "supabase/migrations/2_authz_hook_grants.sql";

    await primeFiles([
      {
        text: '-- authz: hook grants\ngrant execute on function "rbac"."custom_access_token_hook"(jsonb) to supabase_auth_admin;',
      },
    ]);

    const problems = hookGrantProblems(
      context(withHook([ungranted]), {
        config: OWN_HOOK,
        sqlFiles: [
          {
            path,
            text: '-- authz: hook grants\ngrant execute on function "rbac"."custom_access_token_hook"(jsonb) to supabase_auth_admin;',
          },
        ],
      }),
    );

    expect(hookGrantBlock(problems, "migra").split("\n").at(-1)).toBe(
      `-- rbac.custom_access_token_hook(event jsonb) ([auth.hook.custom_access_token]): ${path} grants it; run \`supabase migration up\`.`,
    );
  });

  it("finds no problems without a config.toml", () => {
    expect(
      hookGrantProblems({
        ...context(withHook([ungranted])),
        configToml: undefined,
      }),
    ).toEqual([]);
  });
});

describe("hookGrantBlock forms", () => {
  const fn = hookFn();

  const name =
    "rbac.custom_access_token_hook(event jsonb) ([auth.hook.custom_access_token])";

  it("ignores a function and a grant that only a comment or a string names", async () => {
    const text = `-- authz: access token hook
-- create function rbac.custom_access_token_hook(event jsonb) returns jsonb as $$ select event $$;
select 'grant execute on function rbac.custom_access_token_hook(jsonb) to supabase_auth_admin';
/* grant execute on function rbac.custom_access_token_hook(jsonb) to supabase_auth_admin; */`;

    await primeFiles([{ text }]);

    const problems = hookGrantProblems(
      context(withHook([ungranted]), {
        config: provider(undefined),
        sqlFiles: [{ path: "supabase/schemas/hook.sql", text }],
      }),
    );

    expect(problems.map((problem) => problem.fix.kind)).toEqual(["sql"]);
  });

  it("says so when every hook has its grants", () => {
    expect(hookGrantBlock([])).toBe(
      "-- Every configured Auth hook function has its grants.",
    );
  });

  it.each([
    [
      "pg-delta",
      { kind: "sql", sql: ["grant x;"] },
      ["", `-- ${name}`, "grant x;"],
      "schema file",
    ],
    [
      "migrations",
      { kind: "provider", name: "authz" },
      ["", `-- ${name} is the hook of authz`],
      "new migration",
    ],
    [
      "pg-delta",
      { kind: "migration", file: "schemas/hook.sql" },
      [
        "",
        `-- ${name}: schemas/hook.sql grants it; run \`supabase db schema declarative sync\`, then \`supabase migration up\`.`,
      ],
      "schema file",
    ],
  ] as const)(
    "writes a %s block for a %j fix",
    (workflow, fix, tail, header) => {
      const block = hookGrantBlock(
        [{ hook: "custom_access_token", fn, problems: ["p"], fix }],
        workflow,
      ).split("\n");

      expect(block[1]).toContain(header);
      expect(block.slice(2)).toEqual(tail);
    },
  );

  const provider = (tokenHook: Record<string, unknown> | undefined) =>
    resolveConfig(
      {
        database: { sql: { workflow: "migrations" } },
        auth: {
          authorization: withProvider({
            // SAFETY: the tests patch only the fields the hook checks read.
            tokenHook: tokenHook as never,
          }),
        },
      },
      "/project",
    );

  it.each([
    ["no token hook", undefined, "sql"],
    [
      "a hook without markers",
      { ...stubProvider.tokenHook, markers: undefined },
      "sql",
    ],
    [
      "a marked hook without a command",
      { ...stubProvider.tokenHook, grantsCommand: undefined },
      "provider",
    ],
  ])("picks the fix for a provider with %s", async (_, tokenHook, kind) => {
    await primeFiles([
      {
        text: "-- authz: access token hook\ncreate function rbac.custom_access_token_hook(event jsonb) returns jsonb as $$ select event $$;",
      },
    ]);

    const problems = hookGrantProblems(
      context(withHook([ungranted]), {
        config: provider(tokenHook),
        sqlFiles: [
          {
            path: "supabase/schemas/hook.sql",
            text: "-- authz: access token hook\ncreate function rbac.custom_access_token_hook(event jsonb) returns jsonb as $$ select event $$;",
          },
        ],
      }),
    );

    expect(problems.map((problem) => problem.fix.kind)).toEqual([kind]);
  });

  it("tells the provider's hook without a command and a migrations project how to fix grants", async () => {
    const migration = "supabase/migrations/1_hook.sql";

    const run = (
      tokenHook: Record<string, unknown>,
      sqlFiles: DoctorContext["sqlFiles"],
    ) =>
      runRules(
        context(withHook([ungranted]), {
          config: provider(tokenHook),
          ...(sqlFiles ? { sqlFiles } : {}),
        }),
        only("BS404"),
      );

    await primeFiles([
      {
        text: "create function rbac.custom_access_token_hook(event jsonb) returns jsonb as $$ select event $$;\ngrant execute on function rbac.custom_access_token_hook(jsonb) to supabase_auth_admin;",
      },
    ]);

    const [own] = await run(
      {
        ...stubProvider.tokenHook,
        function: "rbac.custom_access_token_hook",
        grantsCommand: undefined,
      },
      undefined,
    );

    const [behind] = await run(
      { ...stubProvider.tokenHook, markers: undefined },
      [
        {
          path: migration,
          text: "create function rbac.custom_access_token_hook(event jsonb) returns jsonb as $$ select event $$;\ngrant execute on function rbac.custom_access_token_hook(jsonb) to supabase_auth_admin;",
        },
      ],
    );

    expect(own?.message).toMatch(/so let the provider write the grants\.$/);
    expect(behind?.message).toContain(
      `${migration} grants it, so the database is behind the migrations: apply them (\`supabase migration up\`).`,
    );
  });
});

describe("BS308 tenant claim", () => {
  const hookDatabase = (
    claims: unknown,
    user: boolean = true,
  ): LiveDatabase => ({
    describe: "test",
    session: true,
    async query<R>(sql: string) {
      if (sql.includes("auth.users")) {
        return [{ event: user ? "{}" : null }] as R[];
      }

      if (sql.includes("pg_roles")) {
        return [{ member: true }] as R[];
      }

      if (sql.includes("as claims")) {
        if (claims instanceof Error) {
          throw claims;
        }

        return [{ claims }] as R[];
      }

      return [] as R[];
    },
  });

  const tenantConfig = resolveConfig(
    { blocks: { memberships: {}, permissions: { activeTenant: "claim" } } },
    "/project",
  );

  const run = (
    database: LiveDatabase,
    config = tenantConfig,
    hookUser: string | null = "u1",
  ) =>
    runRules(
      context(withHook([hookFn()]), {
        config,
        database,
        ...(hookUser ? { hookUser } : {}),
      }),
      only("BS308"),
    );

  it("warns when the hook's claims have no tenant claim", async () => {
    expect(await run(hookDatabase({ sub: "u1" }))).toMatchObject([
      {
        severity: "warning",
        message: expect.stringContaining("returns no `tenant_id` claim for u1"),
        target: "rbac.custom_access_token_hook(event jsonb):tenant_id",
      },
    ]);
    expect(await run(hookDatabase(JSON.stringify({ sub: "u1" })))).toHaveLength(
      1,
    );
  });

  it("accepts the claim at the top level or in app_metadata", async () => {
    expect(await run(hookDatabase({ tenant_id: "t1" }))).toEqual([]);
    expect(
      await run(hookDatabase({ app_metadata: { tenant_id: "t1" } })),
    ).toEqual([]);
  });

  it("skips other active-tenant sources, missing users, failures and runs without --as", async () => {
    const resolver = resolveConfig(
      {
        blocks: { memberships: {}, permissions: { activeTenant: "resolver" } },
      },
      "/project",
    );

    const empty = hookDatabase({});

    expect(await run(empty, resolver)).toEqual([]);
    expect(
      await run(empty, resolveConfig({ blocks: ["memberships"] }, "/project")),
    ).toEqual([]);
    expect(await run(empty, resolveConfig({}, "/project"))).toEqual([]);
    expect(await run(empty, tenantConfig, null)).toEqual([]);
    expect(await run(hookDatabase({}, false))).toEqual([]);
    expect(await run(hookDatabase(new Error("boom")))).toEqual([]);
    expect(await run(hookDatabase(null))).toHaveLength(1);
  });
});

describe("BS405 --as", () => {
  it("needs a direct session to call the hook", async () => {
    const run = (database?: DoctorContext["database"]) =>
      runRules(
        context(withHook([hookFn()]), {
          hookUser: "u1",
          ...(database ? { database } : {}),
        }),
        only("BS405"),
      );

    expect(await run()).toMatchObject([
      {
        severity: "info",
        message:
          "Measuring the hook's claims needs a direct database connection (local stack, $DATABASE_URL, $SUPABASE_DB_URL or --db-url-stdin).",
        target: "rbac.custom_access_token_hook(event jsonb):claims",
      },
    ]);
    expect(await run({ skipped: "a saved snapshot" })).toMatchObject([
      { message: expect.stringMatching(/--db-url-stdin\): a saved snapshot$/) },
    ]);

    const management: LiveDatabase = {
      describe: "api",
      session: false,
      query: () => Promise.resolve([]),
    };

    expect(await run(management)).toMatchObject([{ severity: "info" }]);
  });

  it("reports a hook call that fails, and rolls back", async () => {
    const queries: string[] = [];

    const database: LiveDatabase = {
      describe: "test",
      session: true,
      async query<R>(sql: string) {
        queries.push(sql);

        if (
          sql.includes("better_supabase.hook_event") &&
          sql.includes("auth.users")
        ) {
          return [{ event: "{}" }] as R[];
        }

        if (sql.includes("pg_roles")) {
          return [{ member: false }] as R[];
        }

        if (sql.includes("octet_length")) {
          throw new Error(
            "function rbac.custom_access_token_hook does not exist",
          );
        }

        return [] as R[];
      },
    };

    const findings = await runRules(
      context(withHook([hookFn()]), { database, hookUser: "u1" }),
      only("BS405"),
    );

    expect(findings).toMatchObject([
      {
        severity: "warning",
        message:
          "Calling rbac.custom_access_token_hook(event jsonb) for u1 failed: function rbac.custom_access_token_hook does not exist",
        object: { kind: "function", name: "custom_access_token_hook" },
      },
    ]);
    expect(queries).not.toContain("set local role supabase_auth_admin");
    expect(queries.at(-1)).toBe("rollback");

    const event = queries.find((sql) =>
      sql.includes("better_supabase.hook_event"),
    );

    expect(event).toContain("'amr', jsonb_build_array(");
    expect(event).toContain("'iss', 'https://doctor.invalid/auth/v1'");
  });

  it("checks only the custom access token hook", async () => {
    const snap: Snapshot = {
      ...base,
      extras: {
        ...base.extras,
        hooks: [
          {
            hook: "send_email",
            schema: "rbac",
            name: "custom_access_token_hook",
            functions: [hookFn({ volatility: "volatile" })],
          },
        ],
      },
    };

    const toml = `[auth.hook.send_email]\nenabled = true\nuri = "pg-functions://postgres/rbac/custom_access_token_hook"\n`;

    expect(
      await runRules(
        context(snap, { configToml: supabaseConfigFromText(toml) }),
        only("BS405"),
      ),
    ).toEqual([]);
  });
});

describe("BS407", () => {
  it("skips hooks without a body and writers the provider does not own", async () => {
    const config = resolveConfig(
      { auth: { authorization: stubProvider } },
      "/project",
    );

    expect(
      await runRules(context(withHook([hookFn()]), { config }), only("BS407")),
    ).toEqual([]);

    const lone = hookFn({
      source: "begin return jsonb_set(event, '{claims,roles}', r); end",
    });

    expect(
      await runRules(context(withHook([lone]), { config }), only("BS407")),
    ).toEqual([]);

    const writer = hookFn({
      source: "begin return jsonb_set(event, '{claims,memberships}', m); end",
    });

    expect(await runRules(context(withHook([writer])), only("BS407"))).toEqual(
      [],
    );
    expect(
      await runRules(context(withHook([writer]), { config }), only("BS407")),
    ).toHaveLength(1);
  });

  it("reports a second permissions writer when the provider owns the claim", async () => {
    const owning = resolveConfig(
      {
        auth: {
          authorization: {
            ...stubProvider,
            tokenHook: {
              ...stubProvider.tokenHook,
              ownedClaims: ["memberships", "permissions"],
            },
          },
        },
      },
      "/project",
    );

    const leaving = resolveConfig(
      { auth: { authorization: stubProvider } },
      "/project",
    );

    const caller = hookFn({
      source:
        "begin return jsonb_set(event, '{claims,perms}', better_supabase.permission_claims(uid)); end",
    });

    expect(
      await runRules(
        context(withHook([caller]), { config: leaving }),
        only("BS407"),
      ),
    ).toEqual([]);

    const [finding] = await runRules(
      context(withHook([caller]), { config: owning }),
      only("BS407"),
    );

    expect(finding?.message).toContain(
      "calls better_supabase.permission_claims",
    );
  });
});

describe("BS407 provider shapes", () => {
  const bare = resolveConfig(
    {
      auth: {
        authorization: withProvider({
          tokenHook: {
            function: "authz.access_token_hook",
            ownedClaims: ["memberships"],
          },
        }),
      },
    },
    "/project",
  );

  const writer = hookFn({
    source:
      "begin return jsonb_build_object('memberships', better_supabase.membership_claims(uid)); end",
  });

  it("reports a writer for a provider without a tenant or registered claims, and skips other hooks", async () => {
    const [finding] = await runRules(
      context(withHook([writer]), { config: bare }),
      only("BS407"),
    );

    expect(finding?.message).toContain(
      "calls better_supabase.membership_claims and writes memberships",
    );
    expect(finding?.location).toMatchObject({ line: 1 });

    const toml = `[auth.hook.send_email]\nenabled = true\nuri = "pg-functions://postgres/rbac/custom_access_token_hook"\n`;

    const snap: Snapshot = {
      ...base,
      extras: {
        ...base.extras,
        hooks: [
          {
            hook: "send_email",
            schema: "rbac",
            name: "custom_access_token_hook",
            functions: [writer],
          },
        ],
      },
    };

    expect(
      await runRules(
        context(snap, {
          config: bare,
          configToml: supabaseConfigFromText(toml),
        }),
        only("BS407"),
      ),
    ).toEqual([]);
  });

  it("reads no hooks from a snapshot without hook introspection", async () => {
    const { hooks: _, ...extras } = base.extras;
    const snap: Snapshot = { ...base, extras };

    expect(
      await runRules(context(snap, { config: bare }), only("BS404")),
    ).toEqual([]);
  });
});

describe("BS420", () => {
  const versioned = resolveConfig(
    {
      auth: {
        authorization: withProvider({
          versions: { function: "authz.user_version" },
        }),
      },
    },
    "/project",
  );

  const reader = hookFn({
    source:
      "begin return jsonb_set(event, '{claims,authz_ver}', to_jsonb(better_supabase.authz_version(uid))); end",
  });

  it("reports the module's version table and a hook that reads it", async () => {
    const findings = await runRules(
      context(withHook([reader]), { config: versioned }),
      only("BS420"),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "better_supabase.user_authz_versions",
      "rbac.custom_access_token_hook(event jsonb)",
    ]);
    expect(findings[1]?.message).toContain("read authz.user_version instead");
  });

  it("skips a provider without versions and a hook that reads none", async () => {
    const config = resolveConfig(
      { auth: { authorization: stubProvider } },
      "/project",
    );

    expect(
      await runRules(context(withHook([reader]), { config }), only("BS420")),
    ).toEqual([]);

    const snapshot: Snapshot = {
      ...withHook([hookFn({ source: "begin return event; end" })]),
      generator: {
        ...base.generator,
        tables: base.generator.tables.filter(
          (table) => table.name !== "user_authz_versions",
        ),
      },
    };

    expect(
      await runRules(context(snapshot, { config: versioned }), only("BS420")),
    ).toEqual([]);
  });
});

describe("BS421", () => {
  const scoped = (using: string): Snapshot => {
    const snapshot = withHook([
      hookFn({
        source:
          "begin select role into r from public.memberships where user_id = uid; return event; end",
      }),
    ]);

    return {
      ...snapshot,
      extras: {
        ...snapshot.extras,
        tables: [
          ...snapshot.extras.tables.filter(
            (table) => table.name !== "memberships",
          ),
          {
            id: 1,
            schema: "public",
            name: "memberships",
            primaryKey: ["id"],
            uniques: [],
            foreignKeys: [],
            checks: [],
            indexes: [],
            triggers: [],
            grants: [],
            policies: [
              {
                name: "bsb_tenant_scope_select",
                command: "select",
                roles: ["public"],
                permissive: false,
                using,
                check: null,
              },
            ],
          },
        ],
      },
    };
  };

  it("reports a security invoker hook that reads a tenant-scoped table", async () => {
    const findings = await runRules(
      context(
        scoped(
          "organization_id IN (SELECT better_supabase.member_organization_ids())",
        ),
      ),
      only("BS421"),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "rbac.custom_access_token_hook(event jsonb)",
    ]);
    expect(findings[0]?.message).toContain("reads public.memberships");
  });

  it("skips an exempt role and a security definer hook", async () => {
    expect(
      await runRules(
        context(
          scoped(
            "organization_id IN (SELECT better_supabase.member_organization_ids()) OR CURRENT_USER = ANY (ARRAY['supabase_auth_admin'::name])",
          ),
        ),
        only("BS421"),
      ),
    ).toEqual([]);

    const definer = withHook([
      hookFn({
        securityDefiner: true,
        source: "begin perform 1 from public.memberships; return event; end",
      }),
    ]);

    expect(await runRules(context(definer), only("BS421"))).toEqual([]);
  });
});

describe("BS410 HTTP auth hooks", () => {
  const httpContext = (toml: string, document = parseToml(toml)) =>
    context(base, {
      configToml: makeSupabaseConfig({
        path: "supabase/config.toml",
        dir: "supabase",
        text: toml,
        document,
        parser: "smol-toml",
        format: "toml",
      }),
    });

  const secret = `v1,whsec_${btoa("k".repeat(32))}`;

  it("reports an HTTP hook and checks a secret read from env()", async () => {
    const toml = `[auth.hook.send_email]
enabled = true
uri = "https://hooks.example.com/email"
secrets = "env(SEND_EMAIL_HOOK_SECRET)"
`;

    const unresolved = await runRules(httpContext(toml), only("BS410"));

    expect(unresolved).toMatchObject([
      {
        severity: "info",
        message: expect.stringContaining(
          "calls https://hooks.example.com/email over HTTP",
        ),
        location: { file: "supabase/config.toml", line: 1 },
      },
    ]);

    const interpolated = parseToml(
      toml.replace(
        "env(SEND_EMAIL_HOOK_SECRET)",
        `${secret}|v1,whsec_c2hvcnQ=`,
      ),
    );

    const findings = await runRules(
      httpContext(toml, interpolated),
      only("BS410"),
    );

    expect(findings.map((finding) => finding.severity)).toEqual([
      "info",
      "error",
    ]);
    expect(findings[1]?.message).toContain(
      "secret 2 decodes to 5 bytes; Standard Webhooks secrets are 24 to 64",
    );
    expect(JSON.stringify(findings)).not.toContain(secret);
  });

  it("flags a committed secret, a bad format, plain http and a missing secret", async () => {
    const toml = `[auth.hook.send_sms]
enabled = true
uri = "http://sms.example.com/hook"
secrets = "whsec_nope"

[auth.hook.mfa_verification_attempt]
enabled = true
uri = "http://127.0.0.1:3000/mfa"

[auth.hook.password_verification_attempt]
enabled = false
uri = "https://off.example.com"
`;

    const findings = await runRules(httpContext(toml), only("BS410"));

    expect(
      findings.map((finding) => [
        finding.target,
        finding.severity,
        finding.message,
      ]),
    ).toEqual([
      ["[auth.hook.send_sms]", "info", expect.stringContaining("over HTTP")],
      [
        "[auth.hook.send_sms]",
        "warning",
        expect.stringContaining("plain http"),
      ],
      [
        "[auth.hook.send_sms]",
        "warning",
        expect.stringContaining("is committed"),
      ],
      [
        "[auth.hook.send_sms]",
        "error",
        expect.stringContaining(
          "secret 1 is not in the `v1,whsec_<base64>` format",
        ),
      ],
      [
        "[auth.hook.mfa_verification_attempt]",
        "info",
        expect.stringContaining("127.0.0.1"),
      ],
      [
        "[auth.hook.mfa_verification_attempt]",
        "error",
        expect.stringContaining("has no `secrets`"),
      ],
    ]);
  });

  it("ignores Postgres function hooks", async () => {
    expect(await runRules(context(base), only("BS410"))).toEqual([]);
  });
});
