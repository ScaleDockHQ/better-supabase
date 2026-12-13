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
    // The adapter reads Mollie's JSON the way the library reads Stripe and
    // PostgREST payloads: fields come off `unknown` through small readers, and
    // an optional field stays absent under exactOptionalPropertyTypes. Findings
    // when measured: no-conditional-empty-object-spread 26,
    // no-known-value-widening 10, no-unsafe-dictionary-type 6,
    // no-unknown-parameters 5, no-runtime-typeof 4 (see docs/decisions/0002
    // for the same call in the library).
    "anti-slop/no-conditional-empty-object-spread": "off",
    "anti-slop/no-known-value-widening": "off",
    "anti-slop/no-unsafe-dictionary-type": "off",
    "anti-slop/no-unknown-parameters": "off",
    "anti-slop/no-runtime-typeof": "off",
  },
});
