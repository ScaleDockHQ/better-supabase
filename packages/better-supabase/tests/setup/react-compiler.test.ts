import { describe, expect, it } from "vitest";

import { compileReactHooks } from "./react-compiler.ts";

type Transform = (code: string, id: string) => Promise<{ code: string } | null>;

/** The plugin's `transform` hook, called the way Vite calls it. */
function transformOf(): Transform {
  const { transform } = compileReactHooks();

  if (typeof transform !== "function") {
    throw new TypeError("compileReactHooks() has no transform function");
  }

  // SAFETY: the hook reads no plugin context, so an empty `this` is enough.
  return transform.bind({} as never) as unknown as Transform;
}

const HOOK = `import { useState } from "react";
export function useCount() {
  const [count] = useState(0);
  return { count };
}
`;

const REF_WRITE = `import { useRef } from "react";
export function useLatest(value) {
  const latest = useRef(value);
  latest.current = value;
  return latest;
}
`;

describe("compileReactHooks", () => {
  it.each([
    "/repo/src/react/hooks.ts",
    "/repo/src/react/native/index.ts",
    "/repo/src/next/client/index.ts",
    "/repo/src/blocks/react-controller.ts",
    "/repo/src/ai-sdk/react/index.ts",
    "/repo/src/ai-sdk/workflow-react/index.ts",
  ])("compiles %s", async (id) => {
    const result = await transformOf()(HOOK, id);

    expect(result?.code).toContain("react/compiler-runtime");
  });

  it.each(["/repo/src/core/runner.ts", "/repo/src/blocks/tasks/index.ts"])(
    "leaves %s as written",
    async (id) => {
      expect(await transformOf()(HOOK, id)).toBeNull();
    },
  );

  it("fails on a hook the compiler would skip", async () => {
    await expect(
      transformOf()(REF_WRITE, "/repo/src/react/latest.ts"),
    ).rejects.toThrow(/ref/iu);
  });
});
