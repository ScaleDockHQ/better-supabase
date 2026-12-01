import { afterEach, describe, expect, it } from "vitest";

import { renderSignal, setRenderSignal } from "../../src/core/render-signal.ts";
import {
  reactCacheSignal,
  registerRenderSignal,
} from "../../src/next/render-signal.ts";

afterEach(() => {
  setRenderSignal(undefined);
});

describe("reactCacheSignal", () => {
  it("reads React 19.2's cacheSignal, which is null outside a render", () => {
    const read = reactCacheSignal();

    expect(read).toBeTypeOf("function");
    expect(read?.()).toBeNull();
  });

  it("registers it, so a read outside a render gets no signal", () => {
    registerRenderSignal();

    expect(renderSignal()).toBeUndefined();
  });
});
