import { PostgrestClient } from "@supabase/postgrest-js";
import { afterEach, describe, expect, it, vi } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import {
  renderSignal,
  setRenderSignal,
  withRenderSignal,
} from "../../src/core/render-signal.ts";
import { schema } from "../fixtures/generated-camel.ts";

const betterSupabase = createSupabase(schema);

/** A client whose requests record their signal and never answer. */
function hangingClient() {
  const signals: (AbortSignal | null | undefined)[] = [];

  const client = new PostgrestClient("http://localhost/rest/v1", {
    fetch: (_input, init) => {
      signals.push(init?.signal);

      return new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () => {
          reject(init.signal?.reason);
        });
      });
    },
  });

  return { client, signals };
}

afterEach(() => {
  setRenderSignal(undefined);
});

describe("render signal", () => {
  it("is undefined without a registered source, or outside a render", () => {
    expect(renderSignal()).toBeUndefined();

    setRenderSignal(() => null);

    expect(renderSignal()).toBeUndefined();

    setRenderSignal(() => {
      throw new Error("outside React's request scope");
    });

    expect(renderSignal()).toBeUndefined();
  });

  it("skips a render that already ended", () => {
    setRenderSignal(() => AbortSignal.abort());

    expect(renderSignal()).toBeUndefined();
  });

  it("combines with the call's own signal", () => {
    const render = new AbortController();
    const call = new AbortController();
    setRenderSignal(() => render.signal);

    expect(withRenderSignal(undefined)).toBe(render.signal);

    const combined = withRenderSignal(call.signal);

    expect(combined?.aborted).toBe(false);

    render.abort();

    expect(combined?.aborted).toBe(true);
  });

  it("aborts a read in flight when the render ends", async () => {
    const render = new AbortController();
    setRenderSignal(() => render.signal);
    const { client } = hangingClient();

    const pending = betterSupabase.connect(client).tags.list();
    render.abort();
    const result = await pending;

    expect(result.ok).toBe(false);
    expect(result.ok ? undefined : result.error.kind).toBe("aborted");
  });

  it("never passes the render's signal to a write", async () => {
    const render = new AbortController();
    setRenderSignal(() => render.signal);
    const { client, signals } = hangingClient();
    const call = new AbortController();

    const pending = betterSupabase
      .connect(client)
      .tags.create(
        { organizationId: "o", name: "a" },
        { returning: false, signal: call.signal },
      );

    await vi.waitFor(() => {
      expect(signals).toHaveLength(1);
    });
    render.abort();

    expect(signals[0]?.aborted).toBe(false);

    call.abort();
    await pending;
  });
});
