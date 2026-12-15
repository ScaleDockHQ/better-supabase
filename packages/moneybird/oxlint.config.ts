import { defineConfig } from "oxlint";

// @boundaries-ignore the root lint and format config is repo tooling, not a package
import root, {
  ignorePatterns,
  library,
  settings,
} from "../../oxlint.config.ts";

export default defineConfig({
  extends: [root, library],
  settings,
  ignorePatterns,
  rules: {
    // The adapter reads Moneybird's JSON off `unknown` through small readers,
    // and an optional field stays absent under exactOptionalPropertyTypes.
    // Findings when measured: no-conditional-empty-object-spread 27,
    // no-runtime-typeof 6, no-unsafe-dictionary-type 3, no-unknown-parameters 3,
    // no-known-value-widening 2 (see docs/agents/providers.md).
    "anti-slop/no-conditional-empty-object-spread": "off",
    "anti-slop/no-known-value-widening": "off",
    "anti-slop/no-unsafe-dictionary-type": "off",
    "anti-slop/no-unknown-parameters": "off",
    "anti-slop/no-runtime-typeof": "off",
  },
});
