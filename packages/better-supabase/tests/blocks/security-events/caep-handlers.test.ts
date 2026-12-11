import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../../src/blocks/security-events/index.ts";

import {
  CAEP_EVENTS,
  caepHandlers,
  createSsfReceiver,
  mintSet,
  RISC_EVENTS,
} from "../../../src/blocks/security-events/index.ts";
import { signingKey, store } from "./fixtures.ts";

const ISSUER = "https://tx.example";

describe("caepHandlers", () => {
  it("ends sessions and deprovisions the resolved user", async () => {
    const calls: [string, Record<string, unknown>][] = [];

    const transport: BlockTransport = {
      call: (_schema, fn, args) => {
        calls.push([fn, { ...args }]);

        return Promise.resolve(true);
      },
    };

    const handlers = caepHandlers({ transport });
    const context = { tenant: "org-1", user: "user-1" };
    const set = {} as never;

    await handlers[CAEP_EVENTS.sessionRevoked]?.(set, context);
    await handlers[CAEP_EVENTS.credentialChange]?.(set, context);
    await handlers[RISC_EVENTS.accountDisabled]?.(set, context);
    await handlers[CAEP_EVENTS.sessionRevoked]?.(set, {
      tenant: "org-1",
      user: undefined,
    });

    expect(calls).toEqual([
      ["end_sessions", { p_user: "user-1" }],
      ["end_sessions", { p_user: "user-1" }],
      [
        "deprovision_member",
        { tenant: "org-1", member: "user-1", end_sessions: true },
      ],
    ]);
  });

  it("needs actions or a transport", () => {
    expect(() => caepHandlers({})).toThrow(TypeError);
  });
});

describe("createSsfReceiver safeguards", () => {
  it("refuses requested events without a handler", () => {
    expect(() =>
      createSsfReceiver({
        transport: store(),
        issuer: ISSUER,
        audience: "rx",
        events: [CAEP_EVENTS.sessionRevoked],
      }),
    ).toThrow(/no handler/);
  });

  it("needs the push authorization and compares it", async () => {
    const t = store();
    const { signer, jwks } = await signingKey();

    expect(() =>
      createSsfReceiver({
        transport: t,
        issuer: ISSUER,
        audience: "rx",
        jwks,
      }).pushHandler(),
    ).toThrow(/authorization/);

    const ended: (string | undefined)[] = [];

    const push = createSsfReceiver({
      transport: t,
      issuer: ISSUER,
      audience: "rx",
      jwks,
      tenant: "org-1",
      authorization: "Bearer push",
      events: [CAEP_EVENTS.sessionRevoked],
      resolveSubject: (set) =>
        set.subject["email"] === "a@acme.test" ? "user-1" : undefined,
      handlers: caepHandlers({
        endSessions: ({ user }) => void ended.push(user),
        deprovision: () => undefined,
      }),
    }).pushHandler();

    const { token } = await mintSet(signer, {
      issuer: ISSUER,
      audience: "rx",
      subject: { format: "email", email: "a@acme.test" },
      event: { type: CAEP_EVENTS.sessionRevoked, claims: {} },
    }).orThrow();

    const send = (authorization: string) =>
      push(
        new Request("https://rx.example/ssf", {
          method: "POST",
          headers: {
            authorization,
            "content-type": "application/secevent+jwt",
          },
          body: token,
        }),
      );

    expect((await send("Bearer wrong")).status).toBe(401);
    expect((await send("Bearer push")).status).toBe(202);
    expect(ended).toEqual(["user-1"]);
  });
});
