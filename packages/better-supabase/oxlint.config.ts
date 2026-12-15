import { defineConfig } from "oxlint";

// @boundaries-ignore the root lint and format config is repo tooling, not a package
import root, {
  ignorePatterns,
  library,
  react,
  restrictedImportPaths,
  restrictedImportPatterns,
  settings,
} from "../../oxlint.config.ts";

export default defineConfig({
  extends: [root, library, react],
  settings,
  ignorePatterns: [
    ...ignorePatterns,
    // Generated fixtures open with a blanket disable for consumers' linters.
    "tests/fixtures/generated*",
    "api/**",
  ],
  rules: {
    // Bundlers read `/* @__PURE__ */` only right before the call it marks.
    "no-inline-comments": ["error", { ignorePattern: "^ @__PURE__ $" }],
    // The core decodes PostgREST, Auth, webhook and storage payloads without
    // a schema dependency (invariant 1), and the CLI's introspection and
    // doctor read catalog rows, config.toml and splinter JSON, so their
    // decoders take `unknown`, branch on `typeof` and build rows as
    // dictionaries. Findings when measured in `src` (core plus CLI):
    // no-runtime-typeof 1,152, no-unsafe-dictionary-type 908,
    // no-unknown-parameters 871. With the tests: no-known-value-widening 645,
    // no-unknown-returns 466 and no-object-parameters 147.
    // Backlog in docs/decisions/0002.
    "anti-slop/no-runtime-typeof": "off",
    "anti-slop/no-unsafe-dictionary-type": "off",
    "anti-slop/no-unknown-parameters": "off",
    "anti-slop/no-unknown-returns": "off",
    "anti-slop/no-known-value-widening": "off",
    "anti-slop/no-object-parameters": "off",
    // exactOptionalPropertyTypes forbids `key: undefined`, and these spreads
    // are how an absent option stays absent; 1,570 findings when measured
    // (1,427 core, 143 CLI).
    "anti-slop/no-conditional-empty-object-spread": "off",
  },
  jsPlugins: [
    {
      name: "block-policies",
      specifier: "../../scripts/oxlint/block-policies.ts",
    },
  ],
  overrides: [
    {
      // Type tests and fakes cast plain objects to classes (`{} as Koa`,
      // `{ code } as AuthError`) to check signatures without constructing
      // them; 12 findings in 8 test files when measured (oxlint 1.96).
      files: ["tests/**"],
      rules: { "typescript/no-unsafe-class-instance-assignment": "off" },
    },
    {
      // ADR 0103: block modules emit Policy values, not `create policy` text.
      files: ["src/sql/modules/**/*.ts"],
      rules: { "block-policies/no-raw-policy": "error" },
    },
    {
      // Generated files and `--check` reports are the same in every locale.
      files: ["src/cli/**"],
      rules: {
        "no-restricted-properties": [
          "error",
          {
            property: "localeCompare",
            message:
              "Its order depends on the machine's locale. Use byCodePoint or byNaturalOrder from src/cli/compare.ts.",
          },
        ],
      },
    },
    {
      // These suites replace React, Next.js, Workflow and SDK modules with
      // partial, loosely typed fakes. `vi.mock(import(...))` checks each fake
      // against the real module's generic signatures; 51 type errors in 28
      // files when measured.
      files: [
        "tests/ai-sdk/react/use-assistant.test.ts",
        "tests/ai-sdk/workflow-react/use-durable-assistant.test.ts",
        "tests/ai-sdk/workflow/server.test.ts",
        "tests/blocks/*/react/*.test.ts",
        "tests/blocks/react-controller.test.ts",
        "tests/cli/doctor/advisors.test.ts",
        "tests/cli/prompts.test.ts",
        "tests/client/index.test.ts",
        "tests/expo/expo.test.ts",
        "tests/next/{bearer,client,durable-cached,next,resources,scopes,support}.test.ts",
        "tests/react/{block-hooks,hooks,record,record-form,record-list}.test.ts",
        "tests/standards/w3c-server-timing.test.ts",
        "tests/stripe/stripe.test.ts",
        "tests/workflow-sdk/{approval-waiter,builder,workflow-sdk}.test.ts",
        "tests/workflow-sdk/world/world.test.ts",
      ],
      plugins: ["vitest"],
      rules: { "vitest/prefer-import-in-mock": "off" },
    },
    {
      // The React hook and React Compiler rules assume React components;
      // these bindings run under Vue, Solid and Svelte, where setup()
      // functions and getters in objects are the idiom. 15 findings when
      // measured (10 react/todo, 5 react/rules-of-hooks).
      files: [
        "src/{vue,solid,svelte}/**/*.ts",
        "tests/{vue,solid,svelte}/**/*.ts",
        "src/blocks/{vue,solid,svelte}-controller.ts",
        "src/blocks/*/{vue,solid,svelte}/*.ts",
        "tests/blocks/{vue,solid,svelte}-controller.test.ts",
      ],
      rules: { "react/rules-of-hooks": "off", "react/todo": "off" },
    },
    {
      // The SQL blocks are one registry of SQL modules (src/sql/registry.ts registry,
      // AGENTS.md); its SQL text is the bulk of the file.
      files: ["src/sql/registry.ts"],
      rules: { "eslint/max-lines": "off" },
    },
    {
      // Each module grew past 1,000 code lines with the AI SDK and chat
      // work on this branch (1,010 to 1,070); splitting them is a refactor of
      // their own. 5 findings when measured.
      files: [
        "src/realtime/topic.ts",
        "src/sql/modules/app-tables.ts",
        "src/sql/modules/usage.ts",
        "src/sql/modules/approvals.ts",
        "src/cli/config-schema.ts",
      ],
      rules: { "eslint/max-lines": "off" },
    },
    {
      // The drive client takes one object per method (ADR 0196), which
      // expands its declarations; 1,021 code lines, 1 finding when measured.
      files: ["src/blocks/drive/drive.ts"],
      rules: { "eslint/max-lines": "off" },
    },
    {
      // The codemod's table of block client methods, one row per method
      // (ADR 0196); 1,161 code lines, 1 finding when measured.
      files: ["src/cli/codemod-object-inputs-data.ts"],
      rules: { "eslint/max-lines": "off" },
    },
    {
      // Relation counts and aggregates are part of the repository API.
      files: ["src/**/*.{ts,tsx}", "tests/**/*.{ts,tsx}"],
      rules: {
        "no-underscore-dangle": [
          "error",
          { allow: ["_count", "_sum", "_avg", "_min", "_max"] },
        ],
      },
    },
    {
      // Runtime entries run on every WinterTC runtime (AGENTS.md invariant 6).
      files: [
        "src/index.ts",
        "src/{ai-sdk,arazzo,asyncapi,auth,bridges,casing,chat-sdk,client,compile,config,core,edge,elysia,env,events,generators,h3,hono,ir,jobs,lint,list,mcp,next,openapi,orpc,otel,overlay,plugins,query,react,react-router,realtime,schema,server,spec,sql,ssr,storage,sveltekit,tanstack-start,webhooks}/**/*.{ts,tsx}",
      ],
      excludeFiles: ["**/*.test.ts", "**/*.test-d.ts", "**/tests/**"],
      rules: {
        "no-restricted-imports": [
          "error",
          {
            paths: [...restrictedImportPaths],
            patterns: [
              ...restrictedImportPatterns,
              {
                group: ["node:*"],
                message:
                  "Runtime entries import no Node built-ins; move this to cli, postgres or testing.",
              },
            ],
          },
        ],
      },
    },
    {
      // Blocks, streams and credentials stay SDK-neutral (ADR 0010): each SDK
      // gets an adapter subpath (`src/ai-sdk`, `src/vercel-connect`) that
      // depends on them, never the other way round; the Vercel SDKs blocks
      // take as ports are typed structurally. 0 findings when added.
      files: [
        "src/blocks/**/*.{ts,tsx}",
        "src/streams/**/*.{ts,tsx}",
        "src/credentials/**/*.{ts,tsx}",
      ],
      rules: {
        "no-restricted-imports": [
          "error",
          {
            paths: [
              ...restrictedImportPaths,
              ...[
                "ai",
                "workflow",
                "chat",
                "@vercel/connect",
                "@vercel/sandbox",
                "@vercel/sdk",
                "@vercel/kms",
                "@vercel/blob",
                "eve",
              ].map((name) => ({
                name,
                message:
                  "Blocks stay SDK-neutral (ADR 0010); put SDK code in an adapter subpath.",
              })),
            ],
            patterns: [
              ...restrictedImportPatterns,
              {
                group: [
                  "ai/*",
                  "@ai-sdk/*",
                  "workflow/*",
                  "@workflow/*",
                  "chat/*",
                ],
                message:
                  "Blocks stay SDK-neutral (ADR 0010); put SDK code in an adapter subpath.",
              },
            ],
          },
        ],
      },
    },
    {
      // The library's env boundary: optional connection defaults for the
      // local stack, NODE_ENV development detection and the CLI environment.
      files: [
        "src/postgres/pool.ts",
        "src/testing/**",
        "src/next/create.ts",
        "src/next/proxy-runtime.ts",
        "src/server/respond.ts",
        "src/core/events.ts",
        // The CLI reads its environment: DATABASE_URL, SUPABASE_BIN and CI.
        "src/cli/core/run.ts",
        "src/cli/bin.ts",
        // The content mapper reads the same variables for the project tsc opens.
        "src/mapper/bin.ts",
        // The Supabase World reads its options as the Workflow SDK's worlds do.
        "src/workflow-sdk/world/world.ts",
        "src/workflow-sdk/world/env.ts",
        "scripts/gen-workflow-ddl.ts",
      ],
      rules: { "node/no-process-env": "off" },
    },
    {
      // ESLint and oxlint load plugins from the module's default export, and
      // WORKFLOW_TARGET_WORLD loads a World factory from it.
      files: ["src/lint/index.ts", "src/workflow-sdk/world/index.ts"],
      rules: { "import/no-default-export": "off" },
    },
  ],
});
