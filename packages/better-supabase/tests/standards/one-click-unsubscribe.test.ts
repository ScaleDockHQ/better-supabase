import { describe, expect, it, vi } from "vitest";

import {
  createUnsubscribeHandler,
  mailHeaders,
  unsubscribeTarget,
} from "../../src/blocks/notifications/index.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const SECRET = "s".repeat(40);

describe(`RFC 8058 one-click unsubscribe (${SPEC_PINS.rfc8058})`, () => {
  it("puts an https target and List-Unsubscribe-Post on notification mail", async () => {
    const target = await unsubscribeTarget({
      url: "https://app.test/unsubscribe",
      secret: SECRET,
      scope: { address: "ada@example.test" },
    });

    const headers = mailHeaders("notification", target);

    expect(headers["List-Unsubscribe"]).toContain("<https://app.test/");
    expect(headers["List-Unsubscribe-Post"]).toBe("List-Unsubscribe=One-Click");
    await expect(
      unsubscribeTarget({
        url: "http://app.test/unsubscribe",
        secret: SECRET,
        scope: { address: "ada@example.test" },
      }),
    ).rejects.toThrow(TypeError);
  });

  it("answers only a POST with the one-click body", async () => {
    const { url } = await unsubscribeTarget({
      url: "https://app.test/unsubscribe",
      secret: SECRET,
      scope: { address: "ada@example.test" },
    });

    const apply = vi.fn(() => AsyncResult.ok(undefined));
    const handle = createUnsubscribeHandler({ secret: SECRET, apply });

    expect((await handle(new Request(url ?? ""))).status).not.toBe(200);
    expect(
      (
        await handle(
          new Request(url ?? "", {
            method: "POST",
            headers: { "content-type": "application/x-www-form-urlencoded" },
            body: "List-Unsubscribe=Other",
          }),
        )
      ).status,
    ).not.toBe(200);
    expect(apply).not.toHaveBeenCalled();

    const response = await handle(
      new Request(url ?? "", {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: "List-Unsubscribe=One-Click",
      }),
    );

    expect(response.status).toBe(200);
    expect(response.headers.get("location")).toBeNull();
    expect(apply).toHaveBeenCalledOnce();
  });
});
