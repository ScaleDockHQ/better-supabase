import { describe, expect, it, vi } from "vitest";

import {
  createUnsubscribeHandler,
  mailHeaders,
  unsubscribeTarget,
} from "../../../src/blocks/notifications/index.ts";
import {
  openUnsubscribeToken,
  unsubscribeToken,
} from "../../../src/blocks/notifications/unsubscribe.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const SECRET = "k".repeat(40);

const URL_BASE = "https://app.test/api/unsubscribe";

const oneClick = (url: string, init: RequestInit = {}): Request =>
  new Request(url, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: "List-Unsubscribe=One-Click",
    ...init,
  });

const fakeNotifications = () => ({
  setPreference: vi.fn(() => AsyncResult.ok(undefined)),
  suppress: vi.fn(() => AsyncResult.ok(true)),
});

describe("unsubscribe tokens", () => {
  it("seals a scope that only the secret opens", async () => {
    const token = await unsubscribeToken(SECRET, {
      address: " Ada@Example.test ",
      userId: "u1",
      type: "task.assigned",
      tenant: "org",
    });

    expect(token).toMatch(/^[\w-]+$/);
    // The whole address in the decoded bytes: a short string can turn up in the
    // random token by itself.
    expect(
      Buffer.from(token, "base64url").toString("latin1").toLowerCase(),
    ).not.toContain("ada@example.test");
    expect(await openUnsubscribeToken(SECRET, token)).toEqual({
      address: "ada@example.test",
      userId: "u1",
      type: "task.assigned",
      tenant: "org",
    });
    expect(await openUnsubscribeToken("o".repeat(40), token)).toBeUndefined();
    expect(await openUnsubscribeToken(SECRET, `${token}x`)).toBeUndefined();
    expect(await openUnsubscribeToken(SECRET, "!!")).toBeUndefined();
    expect(await openUnsubscribeToken(SECRET, "AQ")).toBeUndefined();
  });

  it("refuses a short secret", async () => {
    await expect(
      unsubscribeToken("short", { address: "a@b.test" }),
    ).rejects.toThrow(TypeError);
    expect(() =>
      createUnsubscribeHandler({ secret: "short", apply: vi.fn() }),
    ).toThrow(TypeError);
  });
});

describe("unsubscribeTarget", () => {
  it("builds the one-click URL the mail headers carry", async () => {
    const target = await unsubscribeTarget({
      url: `${URL_BASE}?brand=a`,
      secret: SECRET,
      scope: { address: "a@b.test", list: "sequence:s1" },
      mailto: "mailto:leave@app.test",
    });

    const url = new URL(target.url ?? "");

    expect(url.searchParams.get("brand")).toBe("a");
    expect(target.mailto).toBe("mailto:leave@app.test");
    expect(mailHeaders("notification", target)).toMatchObject({
      "List-Unsubscribe": `<${target.url ?? ""}>, <mailto:leave@app.test>`,
      "List-Unsubscribe-Post": "List-Unsubscribe=One-Click",
    });
  });

  it("refuses a URL that isn't https", async () => {
    await expect(
      unsubscribeTarget({
        url: "http://app.test/u",
        secret: SECRET,
        scope: { address: "a@b.test" },
      }),
    ).rejects.toThrow(/https/);
  });
});

describe("createUnsubscribeHandler", () => {
  it("turns a notification type off for the reader", async () => {
    const notifications = fakeNotifications();
    const handler = createUnsubscribeHandler({ secret: SECRET, notifications });

    const target = await unsubscribeTarget({
      url: URL_BASE,
      secret: SECRET,
      scope: {
        address: "a@b.test",
        userId: "u1",
        type: "task.assigned",
        tenant: "org",
      },
    });

    const response = await handler(oneClick(target.url ?? ""));

    expect(response.status).toBe(200);
    expect(response.headers.get("location")).toBeNull();
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(notifications.setPreference).toHaveBeenCalledWith({
      type: "task.assigned",
      channel: "email",
      enabled: false,
      userId: "u1",
      tenant: "org",
    });
    expect(notifications.suppress).not.toHaveBeenCalled();
  });

  it("suppresses the address for a list and runs apply", async () => {
    const notifications = fakeNotifications();
    const apply = vi.fn(() => AsyncResult.ok(true));

    const handler = createUnsubscribeHandler({
      secret: SECRET,
      notifications,
      apply,
    });

    const target = await unsubscribeTarget({
      url: URL_BASE,
      secret: SECRET,
      scope: { address: "a@b.test", list: "sequence:s1" },
    });

    const form = new FormData();
    form.set("List-Unsubscribe", "One-Click");

    const response = await handler(
      new Request(target.url ?? "", { method: "POST", body: form }),
    );

    expect(response.status).toBe(200);
    expect(notifications.suppress).toHaveBeenCalledWith({
      address: "a@b.test",
      reason: "manual",
      channel: "email",
      detail: { source: "one-click", list: "sequence:s1" },
    });
    expect(apply).toHaveBeenCalledWith({
      address: "a@b.test",
      list: "sequence:s1",
    });
  });

  it("answers only a one-click POST with a valid token", async () => {
    const notifications = fakeNotifications();
    const handler = createUnsubscribeHandler({ secret: SECRET, notifications });

    const target = await unsubscribeTarget({
      url: URL_BASE,
      secret: SECRET,
      scope: { address: "a@b.test" },
    });

    const get = await handler(new Request(target.url ?? ""));

    expect(get.status).toBe(405);
    expect(get.headers.get("allow")).toBe("POST");

    const empty = await handler(oneClick(target.url ?? "", { body: "x=y" }));

    expect(empty.status).toBe(400);
    expect(empty.headers.get("content-type")).toBe("application/problem+json");

    expect((await handler(oneClick(URL_BASE))).status).toBe(404);
    expect((await handler(oneClick(`${URL_BASE}?token=abc`))).status).toBe(404);
    expect(notifications.suppress).not.toHaveBeenCalled();
  });

  it("answers a problem when the write fails", async () => {
    const handler = createUnsubscribeHandler({
      secret: SECRET,
      notifications: {
        setPreference: vi.fn(() => AsyncResult.ok(undefined)),
        suppress: () => AsyncResult.err(dbError("network", "down")),
      },
    });

    const target = await unsubscribeTarget({
      url: URL_BASE,
      secret: SECRET,
      scope: { address: "a@b.test" },
    });

    const response = await handler(oneClick(target.url ?? ""));

    expect(response.status).toBe(503);

    const failing = createUnsubscribeHandler({
      secret: SECRET,
      apply: () => AsyncResult.err(dbError("forbidden", "no")),
    });

    expect((await failing(oneClick(target.url ?? ""))).status).toBe(403);
  });

  it("needs notifications or apply", () => {
    expect(() => createUnsubscribeHandler({ secret: SECRET })).toThrow(
      /notifications, apply/,
    );
  });
});
