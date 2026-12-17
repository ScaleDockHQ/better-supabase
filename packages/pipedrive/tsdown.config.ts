import type { UserConfig } from "tsdown";

import { defineConfig } from "tsdown";

// better-supabase is a peer: the build leaves every import of it as is.
const config: UserConfig = defineConfig({
  entry: ["src/index.ts"],
  platform: "neutral",
  format: "esm",
  dts: true,
  clean: true,
  exports: false,
});

export default config;
