import { posix } from "node:path";

import type { IntegrationName, SqlWorkflow } from "../config/index.ts";
import type { PresetSpec } from "../preset/index.ts";
import type { Framework } from "./project/detect.ts";

import { blockList, groupEntries, INTEGRATION_INFO } from "../config/index.ts";
import { PROVIDER_COMMENT } from "../preset/index.ts";
import { schemaModulePath } from "./gen/emit.ts";
import { isRecord } from "./guards.ts";
import { INTEGRATIONS } from "./names.ts";
import { nextAppFiles, nextPwaFiles } from "./templates-next.ts";

export type Integration = IntegrationName;

export { INTEGRATIONS };

export interface TemplateContext {
  /** `src` or `.`. */
  readonly srcDir: string;
  /** The generated module (`config.output`). */
  readonly generated: string;
  readonly tsExtensions: boolean;
  readonly frameworks: readonly Framework[];
  readonly version: string;
  /**
   * Whether the config installs blocks, so the browser client takes
   * `blockConfig` from `blocks.config.ts`.
   */
  readonly blocks?: boolean;
  /**
   * Whether `gen.contentMapper` is on, which keeps the schema in
   * `generated.ts`. Otherwise the server's schema is in `generated-schema.ts`.
   */
  readonly contentMapper?: boolean;
}

export interface TemplateFile {
  readonly path: string;
  readonly contents: string;
}

export interface IntegrationTemplate {
  readonly packages: readonly string[];
  readonly files: (context: TemplateContext) => TemplateFile[];
  readonly next?: readonly string[];
}

const join = (...parts: string[]): string =>
  posix.normalize(posix.join(...parts));

const libDir = (context: TemplateContext): string =>
  join(context.srcDir, "lib");

/** `lib/supabase/`: the shared definition, `server.ts` and `client.ts`. */
const supabaseDir = (context: TemplateContext): string =>
  join(libDir(context), "supabase");

/** `lib/supabase/index.ts`, imported as `lib/supabase` on both sides. */
export const libEntry = (context: TemplateContext): string =>
  join(supabaseDir(context), "index.ts");

/**
 * Import path of `lib/supabase/index.ts`: the folder, unless the project keeps
 * `.ts` extensions.
 */
function importLib(context: TemplateContext, from: string): string {
  const path = importFrom(context, from, libEntry(context));

  return context.tsExtensions
    ? path
    : path.replace(/^(\.\.?\/.+)\/index$/, "$1");
}

/**
 * Relative import from one project file to another, following the project's
 * extension style.
 */
export function importFrom(
  context: TemplateContext,
  from: string,
  to: string,
  keepTs: boolean = context.tsExtensions,
): string {
  let path = posix.relative(posix.dirname(from), to);

  if (!path.startsWith(".")) {
    path = `./${path}`;
  }

  return keepTs ? path : path.replace(/\.tsx?$/, "");
}

function publicEnv(context: TemplateContext): { url: string; key: string } {
  const read = (prefix: string, access: "process" | "vite") =>
    access === "vite"
      ? {
          url: `import.meta.env.${prefix}SUPABASE_URL`,
          key: `import.meta.env.${prefix}SUPABASE_PUBLISHABLE_KEY`,
        }
      : {
          url: `process.env.${prefix}SUPABASE_URL!`,
          key: `process.env.${prefix}SUPABASE_PUBLISHABLE_KEY!`,
        };

  if (context.frameworks.includes("next")) {
    return read("NEXT_PUBLIC_", "process");
  }

  if (context.frameworks.includes("expo")) {
    return read("EXPO_PUBLIC_", "process");
  }

  if (context.frameworks.includes("vite")) {
    return read("VITE_", "vite");
  }

  return read("", "process");
}

const denoJson = (context: TemplateContext): string =>
  `${JSON.stringify(
    {
      imports: {
        "better-supabase": `npm:better-supabase@^${context.version}`,
        "better-supabase/": `npm:/better-supabase@^${context.version}/`,
        "@supabase/supabase-js": "npm:@supabase/supabase-js@^2",
        zod: "npm:zod@^4",
      },
    },
    null,
    2,
  )}\n`;

/** The module that exports `schema`. */
const schemaModule = (context: TemplateContext): string =>
  context.contentMapper === true
    ? context.generated
    : schemaModulePath(context.generated);

const SHARED = "supabase/functions/_shared/supabase.ts";

function shared(context: TemplateContext): TemplateFile {
  return {
    path: SHARED,
    contents: `import { createSupabase } from 'better-supabase';

import { schema } from '${importFrom(context, SHARED, schemaModule(context), true)}';

export const betterSupabase = createSupabase(schema);
`,
  };
}

/** `supabase/functions/<name>/server.ts`: the function's `bsb`. */
function functionServer(
  name: string,
  contents: (shared: string) => string,
): TemplateFile {
  return {
    path: `supabase/functions/${name}/server.ts`,
    contents: contents("../_shared/supabase.ts"),
  };
}

/**
 * Edge Functions import `_shared/supabase.ts`, so they don't need the app
 * definition.
 */
export const needsLib = (names: readonly Integration[]): boolean =>
  names.length === 0 || names.some((name) => name !== "edge" && name !== "mcp");

/** The grouped `blocks` map as the list the config file holds. */
function listed(blocks: unknown): unknown {
  return isRecord(blocks) ? blockList(blocks) : blocks;
}

/**
 * The config keys `init` writes next to `preset`, from the convention flags and
 * prompts.
 */
export interface ConventionKeys {
  readonly sql?: object;
  readonly blocks?: object;
  /**
   * Writes the comment that points the provider access model at
   * `authorization`.
   */
  readonly provider?: boolean;
  /** The newest migration, written to `doctor.migrationSafety.since`. */
  readonly migrationSince?: string;
  /** Turns on `gen.contentMapper`. */
  readonly contentMapper?: boolean;
  /**
   * `gen.hooks`, for a framework no adapter selects (`vue`, a registered
   * binding).
   */
  readonly hooks?: string;
}

const quote = (text: string): string =>
  `'${text.replaceAll("\\", "\\\\").replaceAll("'", "\\'")}'`;

/** A JSON value as a one-line TypeScript literal with single quotes. */
function literal(value: unknown): string {
  if (Array.isArray(value)) {
    return `[${value.map(literal).join(", ")}]`;
  }

  if (typeof value === "object" && value !== null) {
    const entries = Object.entries(value).map(
      ([name, each]) =>
        `${/^[a-z_$][a-z0-9_$]*$/i.test(name) ? name : quote(name)}: ${literal(each)}`,
    );

    return entries.length === 0 ? "{}" : `{ ${entries.join(", ")} }`;
  }

  return typeof value === "string" ? quote(value) : JSON.stringify(value);
}

/**
 * The files `init` writes: the config and, unless `lib` is false, the
 * isomorphic definition.
 */
export function baseFiles(
  context: TemplateContext,
  casing: "camel" | "snake",
  lib: boolean = true,
  integrations: readonly Integration[] = [],
  workflow: SqlWorkflow = "pg-delta",
  preset?: string | PresetSpec,
  keys: ConventionKeys = {},
): TemplateFile[] {
  const sql = {
    ...(workflow === "pg-delta" ? { layout: "structured" } : { workflow }),
    ...keys.sql,
  };

  const grouped = groupEntries({
    ...(Object.keys(sql).length === 0 ? {} : { sql }),
    ...(keys.blocks === undefined ? {} : { blocks: keys.blocks }),
  });

  const config: TemplateFile = {
    path: "better-supabase.config.ts",
    contents: `import { defineConfig } from 'better-supabase/config';

export default defineConfig({${
      preset === undefined
        ? ""
        : `\n  // Expands into blocks and conventions; \`better-supabase config --preset\` shows what it holds.\n  preset: ${literal(preset)},`
    }
  gen: { casing: '${casing}', file: '${context.generated}'${keys.hooks === undefined ? "" : `, hooks: ${quote(keys.hooks)}`}${keys.contentMapper === true ? ", contentMapper: true" : ""} },${
    grouped["database"] === undefined
      ? ""
      : `\n  database: ${literal(grouped["database"])},`
  }${
    integrations.length > 0
      ? `\n  adapters: [${integrations.map((name) => `'${name}'`).join(", ")}],`
      : ""
  }${keys.provider === true ? `\n${PROVIDER_COMMENT.join("\n")}` : ""}${
    grouped["blocks"] === undefined
      ? ""
      : `\n  blocks: ${literal(listed(grouped["blocks"]))},`
  }
  // \`better-supabase gen\` runs every task this file sets up: types, then
  // sql, spec and seed when they are configured. Pin the list with
  // \`tasks: ['types', 'sql', 'spec']\` in \`gen\`.
  ${
    keys.migrationSince === undefined
      ? "// tooling: { env: { file: '.env.local' }, doctor: { format: 'sarif' } },"
      : `// Doctor checks the migrations after this one for statements that lock tables.\n  tooling: { doctor: { migrationSafety: { since: ${quote(keys.migrationSince)} } } },`
  }
});
`,
  };

  if (!lib) {
    return [config];
  }

  const path = libEntry(context);
  const generated = importFrom(context, path, context.generated);
  const schemaFrom = importFrom(context, path, schemaModule(context));
  // Hermes has no Temporal, and patching the global breaks other libraries.
  const expo = context.frameworks.includes("expo");

  return [
    config,
    {
      path,
      contents: `import { createSupabase } from 'better-supabase';
${expo ? "import { Temporal } from 'temporal-polyfill';\n" : ""}
import { schema } from '${schemaFrom}';

export type { Functions, Models } from '${generated}';

export const betterSupabase = createSupabase(schema${expo ? ", { temporal: Temporal }" : ""});
`,
    },
  ];
}

export const TEMPLATES: Readonly<Record<Integration, IntegrationTemplate>> = {
  client: {
    packages: ["@supabase/ssr"],
    files: (context) => {
      const path = join(supabaseDir(context), "client.ts");
      const env = publicEnv(context);

      const blocks =
        context.blocks === true
          ? importFrom(
              context,
              path,
              join(posix.dirname(context.generated), "blocks.config.ts"),
            )
          : undefined;

      return [
        {
          path,
          contents: `import { createClient } from 'better-supabase/client';

import { betterSupabase } from '${importLib(context, path)}';${
            blocks === undefined
              ? ""
              : `\n\nimport { blockConfig } from '${blocks}';`
          }

export const bsb = createClient(betterSupabase, {${
            blocks === undefined ? "" : "\n  blocks: blockConfig,"
          }
  env: {
    url: ${env.url},
    publishableKey: ${env.key},
  },
  // The server's \`auth.cookie.encode\` must be the same.
  cookies: { encode: 'tokens-only' },
});
`,
        },
      ];
    },
  },
  next: {
    packages: ["@supabase/ssr", "@supabase/server", "server-only"],
    files: (context) => {
      const server = join(supabaseDir(context), "server.ts");
      const proxy = join(context.srcDir, "proxy.ts");

      return [
        {
          path: server,
          contents: `import 'server-only';

import { createNext } from 'better-supabase/next';

import { betterSupabase } from '${importLib(context, server)}';

export const bsb = createNext(betterSupabase, { auth: { cookie: { encode: 'tokens-only' } } });
`,
        },
        ...nextAppFiles(context, server, (file, to) =>
          importFrom(context, file, to),
        ),
        ...nextPwaFiles(context),
        {
          path: proxy,
          contents: `import type { NextRequest } from 'next/server';

import { bsb } from '${importFrom(context, proxy, server)}';

export const proxy = (request: NextRequest) => bsb.proxy(request);

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico|.*\\\\.(?:svg|png|jpg|webp|html|webmanifest)$).*)'],
};
`,
        },
      ];
    },
    next: [
      "Read the session in Server Components with `const { db } = await bsb.context()`.",
    ],
  },
  react: {
    packages: ["@tanstack/react-query"],
    files: (context) => {
      const client = join(supabaseDir(context), "client.ts");

      const providers = context.frameworks.includes("next")
        ? join(context.srcDir, "app", "providers.tsx")
        : join(context.srcDir, "providers.tsx");

      const hooks = join(libDir(context), "hooks.ts");

      return [
        {
          path: providers,
          contents: `${context.frameworks.includes("next") ? "'use client';\n\n" : ""}import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { BetterSupabaseProvider } from 'better-supabase/react';
import { type ReactNode, useState } from 'react';

import { bsb } from '${importFrom(context, providers, client)}';

export function Providers({ children }: { children: ReactNode }) {
  const [queryClient] = useState(() => new QueryClient());
  return (
    <QueryClientProvider client={queryClient}>
      <BetterSupabaseProvider client={bsb} queryClient={queryClient}>
        {children}
      </BetterSupabaseProvider>
    </QueryClientProvider>
  );
}
`,
        },
        {
          path: hooks,
          contents: `import { createHooks } from 'better-supabase/react';

import type { bsb } from '${importFrom(context, hooks, client)}';

export const { useDb, useQueries, useAuth, useSupabase } = createHooks<typeof bsb>();
`,
        },
      ];
    },
    next: ["Wrap your app in <Providers>."],
  },
  hono: {
    packages: ["hono", "@supabase/server"],
    files: (context) => {
      const path = join(context.srcDir, "server.ts");

      return [
        {
          path,
          contents: `import { Hono } from 'hono';
import { type HonoEnv, createHono } from 'better-supabase/hono';

import { betterSupabase, type Functions, type Models } from '${importLib(context, path)}';

export const bsb = createHono(betterSupabase, { auth: { cookie: { encode: 'tokens-only' } } });

const app = new Hono<HonoEnv<Models, Functions, unknown>>()
  .onError(bsb.onError)
  .use('/api/*', bsb.middleware())
  .get('/api/me', (c) => c.json({ kind: c.var.auth.kind }));

export default app;
`,
        },
      ];
    },
  },
  orpc: {
    packages: ["@orpc/server", "@supabase/server"],
    files: (context) => {
      const path = join(context.srcDir, "router.ts");

      return [
        {
          path,
          contents: `import { os } from '@orpc/server';
import { createOrpc, type OrpcRequestContext } from 'better-supabase/orpc';

import { betterSupabase } from '${importLib(context, path)}';

export const bsb = createOrpc(betterSupabase, { auth: { cookie: { encode: 'tokens-only' } } });

const base = os.$context<OrpcRequestContext>();
const authed = base.use(bsb.middleware());

export const router = {
  me: authed.handler(({ context }) => ({ kind: context.auth.kind })),
};
`,
        },
      ];
    },
  },
  edge: {
    packages: [],
    files: (context) => [
      shared(context),
      functionServer(
        "api",
        (shared) => `import { createEdge } from 'better-supabase/edge';

import { betterSupabase } from '${shared}';

export const bsb = createEdge(betterSupabase, { cors: true, auth: { cookie: { encode: 'tokens-only' } } });
`,
      ),
      {
        path: "supabase/functions/api/index.ts",
        contents: `import { bsb } from './server.ts';

Deno.serve(bsb.handler((_request, { auth }) => ({ kind: auth.kind })));
`,
      },
      { path: "supabase/functions/api/deno.json", contents: denoJson(context) },
    ],
    next: ["Serve it locally with `supabase functions serve api`."],
  },
  expo: {
    packages: [
      "expo-server",
      "expo-secure-store",
      "@supabase/supabase-js",
      "temporal-polyfill",
    ],
    files: (context) => {
      const server = join(supabaseDir(context), "expo.ts");
      const native = join(supabaseDir(context), "client.native.ts");
      const middleware = join(context.srcDir, "app", "+middleware.ts");
      const env = publicEnv(context);

      return [
        {
          path: server,
          contents: `import { createExpo } from 'better-supabase/expo';

import { betterSupabase } from '${importLib(context, server)}';

export const bsb = createExpo(betterSupabase, { auth: { cookie: { encode: 'tokens-only' } } });
`,
        },
        {
          path: native,
          contents: `import { createClient as createSupabaseClient } from '@supabase/supabase-js';
import { autoRefreshOnForeground, createNativeClient, secureStorage } from 'better-supabase/client/native';
import * as SecureStore from 'expo-secure-store';
import { AppState } from 'react-native';

import { betterSupabase } from '${importLib(context, native)}';

const supabase = createSupabaseClient(${env.url}, ${env.key}, {
  auth: {
    storage: secureStorage(SecureStore),
    autoRefreshToken: true,
    persistSession: true,
    detectSessionInUrl: false,
  },
});

autoRefreshOnForeground(supabase, AppState);

export const bsb = createNativeClient(betterSupabase, supabase);
`,
        },
        {
          path: middleware,
          contents: `import { bsb } from '${importFrom(context, middleware, server)}';

export default bsb.middleware();
`,
        },
      ];
    },
    next: [
      "Load data as the caller with `export const loader = bsb.loader((ctx) => ctx.db.customers.list())`.",
      "Metro picks `client.native.ts` on iOS and Android and `client.ts` (cookie sessions) on the web.",
    ],
  },
  mcp: {
    packages: [],
    files: (context) => [
      shared(context),
      functionServer(
        "mcp",
        (shared) => `import { createMcp } from 'better-supabase/mcp';

import { betterSupabase } from '${shared}';

export const bsb = createMcp(betterSupabase, {
  name: 'app',
  version: '0.1.0',
  resources: {},
});
`,
      ),
      {
        path: "supabase/functions/mcp/index.ts",
        contents: `import { bsb } from './server.ts';

Deno.serve(bsb.fetch);
`,
      },
      { path: "supabase/functions/mcp/deno.json", contents: denoJson(context) },
    ],
    next: [
      "List tables under `resources` to expose them as tools, e.g. `customers: true`.",
      "Add `[functions.mcp] verify_jwt = false` and `[auth.oauth_server] enabled = true` to the Supabase config (`supabase/config.toml` or `config.jsonc`): the function verifies the OAuth token itself, so the gateway's JWT check would reject the MCP client first. Keep `verify_jwt` on for functions that use `auth: 'user'`.",
    ],
  },
};

/** The integration and what it requires, dependencies first, without duplicates. */
export function resolveIntegrations(
  names: readonly Integration[],
): Integration[] {
  const ordered: Integration[] = [];

  const visit = (name: Integration): void => {
    if (ordered.includes(name)) {
      return;
    }

    for (const dependency of INTEGRATION_INFO[name].requires) {
      visit(dependency);
    }

    ordered.push(name);
  };

  for (const name of names) {
    visit(name);
  }

  return ordered;
}

export function isIntegration(name: string): name is Integration {
  // SAFETY: includes only compares values, so any name is safe to look up.
  return (INTEGRATIONS as readonly string[]).includes(name);
}

/** Integrations `init` adds for the frameworks it finds. */
export function suggestedIntegrations(
  frameworks: readonly Framework[],
): Integration[] {
  const names: Integration[] = [];

  for (const framework of frameworks) {
    switch (framework) {
      case "next": {
        names.push("next");
        break;
      }

      case "hono": {
        names.push("hono");
        break;
      }

      case "orpc": {
        names.push("orpc");
        break;
      }

      case "vite": {
        names.push("client");
        break;
      }

      case "expo": {
        names.push("expo");
        break;
      }

      case "tanstack-query": {
        names.push("react");
        break;
      }

      default: {
        const unreachable: never = framework;
        throw new TypeError(`Unknown framework ${String(unreachable)}`);
      }
    }
  }

  return resolveIntegrations(names);
}
