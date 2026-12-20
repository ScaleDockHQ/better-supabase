import { describe, expect, it, vi } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { UploadTarget } from "../../src/react/storage.ts";

import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { useUpload } from "../../src/react/storage.ts";
import { mountHook } from "../fixtures/react-root.ts";

interface Stored {
  readonly path: string;
}

/** One `bucket.upload()` call the test finishes by hand. */
interface Call {
  readonly signal: AbortSignal;
  readonly progress: (fraction: number) => void;
  readonly finish: (path: string) => void;
}

/** A bucket whose uploads stay in flight until the test ends them. */
function slowBucket(): {
  readonly bucket: UploadTarget<{ id: string }, Stored>;
  readonly calls: Call[];
} {
  const calls: Call[] = [];

  return {
    calls,
    bucket: {
      upload: (_target, _body, options) =>
        AsyncResult.from(
          () =>
            new Promise<Result<Stored>>((resolve) => {
              const signal = options?.signal ?? new AbortController().signal;

              signal.addEventListener("abort", () => {
                resolve(err(dbError("network", "The upload was aborted")));
              });

              calls.push({
                signal,
                progress: (fraction) => options?.onProgress?.(fraction),
                finish: (path) => {
                  resolve(ok({ path }));
                },
              });
            }),
        ),
    },
  };
}

describe("useUpload in a real React tree", () => {
  it("keeps an upload running while its route is hidden with <Activity>", async () => {
    const { bucket, calls } = slowBucket();
    const onSuccess = vi.fn();
    const view = await mountHook(() => useUpload(bucket, { onSuccess }));

    let pending: Promise<Result<Stored>> | undefined;

    await view.act(() => {
      pending = view.result.upload({ id: "a" }, "body");
    });

    expect(view.result.status).toBe("uploading");

    await view.hide();

    expect(calls[0]?.signal.aborted).toBe(false);

    await view.act(() => {
      calls[0]?.progress(0.5);
    });

    await view.show();

    expect(view.result).toMatchObject({ status: "uploading", progress: 0.5 });

    await view.act(async () => {
      calls[0]?.finish("a.png");
      await pending;
    });

    expect(view.result).toMatchObject({
      status: "done",
      progress: 1,
      data: { path: "a.png" },
    });
    expect(onSuccess).toHaveBeenCalledExactlyOnceWith({ path: "a.png" });

    await view.unmount();
  });

  it("shows an upload that finished while its route was hidden", async () => {
    const { bucket, calls } = slowBucket();
    const onSuccess = vi.fn();
    const view = await mountHook(() => useUpload(bucket, { onSuccess }));

    let pending: Promise<Result<Stored>> | undefined;

    await view.act(() => {
      pending = view.result.upload({ id: "a" }, "body");
    });

    await view.hide();

    await view.act(async () => {
      calls[0]?.finish("a.png");
      await pending;
    });

    expect(onSuccess).toHaveBeenCalledExactlyOnceWith({ path: "a.png" });

    await view.show();

    expect(view.result).toMatchObject({
      status: "done",
      data: { path: "a.png" },
    });

    await view.unmount();
  });

  it("never stays on uploading after abort() while hidden", async () => {
    const { bucket, calls } = slowBucket();
    const view = await mountHook(() => useUpload(bucket));

    await view.act(() => {
      void view.result.upload({ id: "a" }, "body");
    });

    await view.hide();

    await view.act(() => {
      view.result.abort();
    });

    expect(calls[0]?.signal.aborted).toBe(true);

    await view.show();

    expect(view.result.status).toBe("idle");

    await view.unmount();
  });

  it("survives Strict Mode's second effect run, hidden and shown", async () => {
    const { bucket, calls } = slowBucket();
    const view = await mountHook(() => useUpload(bucket), { strict: true });

    let pending: Promise<Result<Stored>> | undefined;

    await view.act(() => {
      pending = view.result.upload({ id: "a" }, "body");
    });

    await view.hide();
    await view.show();

    expect(calls).toHaveLength(1);
    expect(calls[0]?.signal.aborted).toBe(false);

    await view.act(async () => {
      calls[0]?.finish("a.png");
      await pending;
    });

    expect(view.result).toMatchObject({
      status: "done",
      data: { path: "a.png" },
    });

    await view.unmount();
  });

  it("aborts the upload in flight on a real unmount", async () => {
    const { bucket, calls } = slowBucket();
    const onSuccess = vi.fn();
    const onError = vi.fn();

    const view = await mountHook(() =>
      useUpload(bucket, { onSuccess, onError }),
    );

    let pending: Promise<Result<Stored>> | undefined;

    await view.act(() => {
      pending = view.result.upload({ id: "a" }, "body");
    });

    await view.unmount();

    expect(calls[0]?.signal.aborted).toBe(true);
    await expect(pending).resolves.toMatchObject({ ok: false });
    expect(onSuccess).not.toHaveBeenCalled();
    expect(onError).not.toHaveBeenCalled();
  });

  it("aborts on unmount in Strict Mode and while hidden", async () => {
    for (const strict of [false, true]) {
      const { bucket, calls } = slowBucket();
      const view = await mountHook(() => useUpload(bucket), { strict });

      await view.act(() => {
        void view.result.upload({ id: "a" }, "body");
      });

      await view.hide();

      expect(calls[0]?.signal.aborted).toBe(false);

      await view.unmount();

      expect(calls[0]?.signal.aborted).toBe(true);
    }
  });
});
