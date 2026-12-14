import type { ViteUserConfig } from "vitest/config";

import { defineConfig } from "vitest/config";

// Workspace packages resolve to their TypeScript source, so the tests run
// without building better-supabase first.
const conditions = [
  "@better-supabase/source",
  "module",
  "node",
  "development|production",
];

const config: ViteUserConfig = defineConfig({
  test: { include: ["tests/**/*.test.ts"] },
  resolve: { conditions },
  ssr: { resolve: { conditions } },
});

export default config;
