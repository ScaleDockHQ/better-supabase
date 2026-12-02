import type { Plugin } from "vitest/config";

import { transformAsync } from "@babel/core";
import reactCompiler from "babel-plugin-react-compiler";

/**
 * The library's hooks and components, as apps with the React Compiler on
 * compile them (Next.js `reactCompiler: true`, Expo).
 */
const HOOKS =
  /\/src\/(?:react|client|realtime|next\/(?:client|offline|auth-gate))\/[^?]+\.tsx?$/u;

/**
 * Compiles the hooks with the React Compiler before the unit tests import them,
 * so the tests check the memoized code apps run. A function the compiler cannot
 * compile (a ref write during render, a value block in a try/catch) stays as
 * written, as it does in an app; `critical_errors` fails only on the compiler's
 * own invariants.
 */
export function compileReactHooks(): Plugin {
  return {
    name: "better-supabase:react-compiler",
    enforce: "pre",
    async transform(code, id) {
      if (!HOOKS.test(id) || !code.includes('from "react"')) {
        return null;
      }

      const result = await transformAsync(code, {
        filename: id,
        babelrc: false,
        configFile: false,
        parserOpts: { plugins: ["typescript", "jsx"] },
        plugins: [[reactCompiler, { panicThreshold: "none" }]],
        sourceMaps: true,
      });

      if (typeof result?.code !== "string") {
        return null;
      }

      return { code: result.code, map: JSON.stringify(result.map) };
    },
  };
}
