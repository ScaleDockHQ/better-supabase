import { afterEach, describe, expect, it, vi } from "vitest";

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

describe("reactCacheSignal on React before 19.2", () => {
  it("is undefined without cacheSignal", async () => {
    vi.resetModules();
    vi.doMock(import("react"), () => ({}));

    const { reactCacheSignal: read } =
      await import("../../src/next/render-signal.ts");

    expect(read()).toBeUndefined();

    vi.doUnmock("react");
    vi.resetModules();
  });

  it("passes on the AbortSignal a render's cacheSignal returns", async () => {
    const signal = new AbortController().signal;

    vi.resetModules();
    vi.doMock(import("react"), () => ({ cacheSignal: () => signal }));

    const { reactCacheSignal: read } =
      await import("../../src/next/render-signal.ts");

    expect(read()?.()).toBe(signal);

    vi.doUnmock("react");
    vi.resetModules();
  });
});
