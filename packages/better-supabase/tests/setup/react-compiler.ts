import type { Plugin } from "vitest/config";

import { transformAsync } from "@babel/core";
import reactCompiler from "babel-plugin-react-compiler";

/**
 * Every file with a hook or a component, as apps with the React Compiler on
 * compile them (Next.js `reactCompiler: true`, Expo): the React, client,
 * Realtime, Next.js client and AI SDK bindings, and the block hooks in
 * `src/blocks/react-*.ts`.
 */
const HOOKS =
  /\/src\/(?:(?:react|client|realtime|next\/(?:client|offline|auth-gate)|ai-sdk\/(?:react|workflow-react))\/[^?]+|blocks\/react-[^/?]+)\.tsx?$/u;

/**
 * Compiles the hooks with the React Compiler before the unit tests import them,
 * so the tests check the memoized code apps run. `all_errors` fails the
 * transform on any function the compiler would skip (a ref write during render,
 * a conditional inside `try`), so a hook that loses its memoization in an app
 * fails here first.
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
        plugins: [[reactCompiler, { panicThreshold: "all_errors" }]],
        sourceMaps: true,
      });

      if (typeof result?.code !== "string") {
        return null;
      }

      return { code: result.code, map: JSON.stringify(result.map) };
    },
  };
}
