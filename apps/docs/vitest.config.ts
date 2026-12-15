import { defineConfig } from "vitest/config";

// Workspace packages resolve to their TypeScript source, so the tests never
// wait for the library build (turbo runs `test` without `^build`). `module` is
// left out: it picks `@opentelemetry/api`'s ESM build, whose extensionless
// imports Node can't load.
const conditions = [
  "@better-supabase/source",
  "node",
  "development|production",
];

export default defineConfig({
  test: { include: ["tests/**/*.test.{ts,tsx}"] },
  resolve: { conditions },
  ssr: { resolve: { conditions } },
});
