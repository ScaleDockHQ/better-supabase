import { defineConfig } from "oxlint";

// @boundaries-ignore the root lint and format config is repo tooling, not a package
import root, { ignorePatterns, settings } from "../../../oxlint.config.ts";

// tsgolint has no --runExternalCode, and from 7.1 it rejects a tsconfig with
// contentMappers instead of reading schema.bsb as an error type. So this
// example lints without type information, and `tsc --runExternalCode` in
// typecheck checks the types. Oxlint only reads `options` from the config it
// starts with, so this file is not named oxlint.config.ts, which would make it
// a nested config of every lint from the root; the root config skips this
// folder instead, and the `lint` script passes this file with -c.
export default defineConfig({
  extends: [root],
  settings,
  ignorePatterns,
  options: { typeAware: false },
  overrides: [
    {
      // Examples read env where they create the client, the way the
      // generated templates do, so they stay copyable.
      files: ["**/*.ts"],
      rules: { "node/no-process-env": "off" },
    },
  ],
});
