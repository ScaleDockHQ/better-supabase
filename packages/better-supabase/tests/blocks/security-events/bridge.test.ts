import { describe, expect, it } from "vitest";

import type { EmitSecurityEventInput } from "../../../src/blocks/security-events/index.ts";

import {
  CAEP_EVENTS,
  createSecurityEventsBridge,
  RISC_EVENTS,
} from "../../../src/blocks/security-events/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

function bridge() {
  const sent: EmitSecurityEventInput[] = [];

  const value = createSecurityEventsBridge({
    transmitter: {
      emit: (input) => {
        sent.push(input);

        return AsyncResult.ok({
          streams: 1,
          dispatched: 1,
          queued: 0,
          held: 0,
        });
      },
    },
    subject: (id) => ({ format: "email", email: `${id}@acme.test` }),
  });

  return { value, sent };
}

describe("createSecurityEventsBridge", () => {
  it("maps API key and support session events to CAEP SETs", async () => {
    const { value, sent } = bridge();

    await value
      .handle({
        type: "api_key.revoked",
        data: { keyId: "k", userId: "u1", organizationId: "o1", name: "CI" },
      })
      .orThrow();
    await value
      .handle({
        type: "support_session.started",
        data: { adminId: "a", targetUserId: "u2", organizationId: null },
      })
      .orThrow();

    expect(
      await value.handle({ type: "task.created", data: {} }).orThrow(),
    ).toBeUndefined();
    expect(
      await value
        .handle({ type: "api_key.created", data: { keyId: "k" } })
        .orThrow(),
    ).toBeUndefined();

    expect(sent.map((input) => [input.event.type, input.tenant])).toEqual([
      [CAEP_EVENTS.credentialChange, "o1"],
      [CAEP_EVENTS.sessionEstablished, null],
    ]);
    expect(sent[0]?.subject).toEqual({
      format: "email",
      email: "u1@acme.test",
    });
    expect(sent[0]?.event.claims).toMatchObject({
      credential_type: "api-key",
      change_type: "revoke",
      friendly_name: "CI",
    });
  });

  it("emits session, account and credential changes", async () => {
    const { value, sent } = bridge();

    await value.sessionsEnded({ userId: "u1", tenant: "o1" }).orThrow();
    await value.accountDisabled({ userId: "u1", tenant: "o1" }).orThrow();
    await value
      .credentialChanged({
        userId: "u1",
        change: "create",
        credentialType: "fido2-platform",
      })
      .orThrow();

    expect(sent.map((input) => input.event.type)).toEqual([
      CAEP_EVENTS.sessionRevoked,
      RISC_EVENTS.accountDisabled,
      CAEP_EVENTS.credentialChange,
    ]);
  });
});
