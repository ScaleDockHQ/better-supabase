import { describe, expect, it } from "vitest";

import type {
  ProviderCall,
  TelephonyProvider,
} from "../../../src/blocks/telephony/index.ts";
import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import {
  callInputSchema,
  createTelephony,
  phoneNumberInputSchema,
  telephonyBlock,
} from "../../../src/blocks/telephony/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fakeTransport } from "../inbox/fixtures.ts";

const AT = "2026-01-01T00:00:00Z";

const callRow = {
  id: "k1",
  organizationId: "org",
  direction: "in",
  status: "completed",
  fromNumber: "+14155550111",
  toNumber: "+14155550100",
  numberId: "n1",
  subjectType: "contact",
  subjectId: "p1",
  userId: null,
  startedAt: AT,
  answeredAt: AT,
  endedAt: null,
  durationSeconds: 120,
  recordingPath: "recordings/k1.mp3",
  recordingConsent: true,
  transcript: null,
  summary: "Asked about a refund",
  provider: "twilio",
  providerCallId: "CA1",
  createdAt: AT,
  updatedAt: AT,
};

const numberRow = {
  id: "n1",
  organizationId: "org",
  e164: "+14155550100",
  label: null,
  provider: "twilio",
  providerRef: null,
  forwardTo: "+14155550199",
  recordingMode: "consent",
  status: "disabled",
  createdAt: AT,
  updatedAt: AT,
};

const answers = {
  upsert_phone_number: numberRow,
  delete_phone_number: true,
  list_phone_numbers: [{ ...numberRow, status: "active" }],
  log_call: callRow,
  update_call: callRow,
  get_call: callRow,
  page_calls: { items: [callRow], hasMore: false, nextCursor: null },
  calls_of: [callRow],
  record_call: callRow,
};

const provider = (calls: readonly ProviderCall[]): TelephonyProvider => ({
  name: "twilio",
  parseWebhook: async (request) => {
    if (request.headers.get("x-signature") !== "ok") {
      throw new Error("bad signature");
    }

    return calls;
  },
  dial: async ({ to }) => {
    if (to === "+0") {
      throw new Error("no line");
    }

    return { providerCallId: "CA9" };
  },
});

const webhook = (signature = "ok"): Request =>
  new Request("https://app.example.com/api/telephony", {
    method: "POST",
    headers: { "x-signature": signature },
  });

describe("createTelephony", () => {
  it("manages numbers and reads the call log", async () => {
    const { transport, call } = fakeTransport(answers);
    const telephony = createTelephony({ transport });

    const saved = await telephony
      .upsertNumber({
        organizationId: "org",
        number: { e164: "+14155550100", provider: "twilio" },
      })
      .orThrow();

    expect(saved).toMatchObject({
      label: undefined,
      providerRef: undefined,
      forwardTo: "+14155550199",
      recordingMode: "consent",
      status: "disabled",
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "upsert_phone_number",
      { tenant: "org", number: { e164: "+14155550100", provider: "twilio" } },
    );
    expect(await telephony.removeNumber("n1").orThrow()).toBe(true);
    expect(
      (await telephony.numbers({ organizationId: "org" }).orThrow())[0]?.status,
    ).toBe("active");

    const got = await telephony.get("k1").orThrow();

    expect(got).toMatchObject({
      direction: "in",
      subjectId: "p1",
      userId: undefined,
      endedAt: undefined,
      durationSeconds: 120,
      transcript: undefined,
      recordingConsent: true,
      answeredAt: Temporal.Instant.from(AT),
    });

    const page = await telephony.page({ organizationId: "org" }).orThrow();

    expect(page.items.map((row) => row.id)).toEqual(["k1"]);

    await telephony
      .callsOf({ subject: { type: "contact", id: "p1" } })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "calls_of", {
      subject_type: "contact",
      subject_id: "p1",
      max_count: null,
    });

    await telephony
      .callsOf({ subject: { type: "contact", id: "p1" }, limit: 5 })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "calls_of", {
      subject_type: "contact",
      subject_id: "p1",
      max_count: 5,
    });
  });

  it("logs and changes a call", async () => {
    const { transport, call } = fakeTransport(answers);
    const telephony = createTelephony({ transport });

    await telephony
      .logCall({
        organizationId: "org",
        call: {
          direction: "out",
          from: "+14155550100",
          to: "+14155550111",
          startedAt: Temporal.Instant.from(AT),
          answeredAt: Temporal.Instant.from(AT),
          endedAt: Temporal.Instant.from(AT),
        },
      })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "log_call", {
      tenant: "org",
      call: {
        direction: "out",
        from: "+14155550100",
        to: "+14155550111",
        startedAt: AT,
        answeredAt: AT,
        endedAt: AT,
      },
    });

    await telephony
      .updateCall({
        callId: "k1",
        summary: "x",
        transcript: null,
        subject: { type: "contact", id: "p1" },
      })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "update_call", {
      call: "k1",
      patch: {
        summary: "x",
        transcript: null,
        subjectType: "contact",
        subjectId: "p1",
      },
    });

    await telephony.updateCall({ callId: "k1", subject: null }).orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "update_call", {
      call: "k1",
      patch: { subjectType: null, subjectId: null },
    });

    await telephony.updateCall({ callId: "k1" }).orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "update_call", {
      call: "k1",
      patch: {},
    });
  });

  it("records a provider's call with or without an organization", async () => {
    const { transport, call } = fakeTransport(answers);
    const telephony = createTelephony({ transport });

    await telephony
      .record({ call: { direction: "in", from: "+1", to: "+2", userId: "u1" } })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "record_call", {
      tenant: null,
      call: { direction: "in", from: "+1", to: "+2", userId: "u1" },
    });

    await telephony
      .record({
        organizationId: "org",
        call: { direction: "in", from: "+1", to: "+2" },
      })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "record_call", {
      tenant: "org",
      call: { direction: "in", from: "+1", to: "+2" },
    });
  });
});

describe("webhook", () => {
  it("records what the provider reports", async () => {
    const { transport, call } = fakeTransport(answers);

    const telephony = createTelephony({
      transport,
      provider: provider([
        { direction: "in", from: "+1", to: "+2", providerCallId: "CA1" },
        { provider: "other", direction: "out", from: "+2", to: "+1" },
      ]),
    });

    const response = await telephony.webhook(webhook());

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ received: 2 });
    expect(call).toHaveBeenCalledWith("better_supabase", "record_call", {
      tenant: null,
      call: {
        direction: "in",
        from: "+1",
        to: "+2",
        providerCallId: "CA1",
        provider: "twilio",
      },
    });
    expect(call).toHaveBeenLastCalledWith("better_supabase", "record_call", {
      tenant: null,
      call: { direction: "out", from: "+2", to: "+1", provider: "other" },
    });
  });

  it("answers 400 for a request the provider refuses, 501 without a provider and the failure of a write", async () => {
    const { transport } = fakeTransport(answers);

    const rejected = await createTelephony({
      transport,
      provider: provider([]),
    }).webhook(webhook("no"));

    expect(rejected.status).toBe(400);
    expect(await rejected.json()).toMatchObject({
      status: 400,
      code: "CALL_WEBHOOK_REFUSED",
    });
    expect(
      (await createTelephony({ transport }).webhook(webhook())).status,
    ).toBe(501);

    const unknown = fakeTransport({
      record_call: () => {
        throw Object.assign(new Error("no number"), {
          code: "P0002",
          hint: "CALL_NUMBER_UNKNOWN",
        });
      },
    });

    const refused = await createTelephony({
      transport: unknown.transport,
      provider: provider([{ direction: "in", from: "+1", to: "+2" }]),
    }).webhook(webhook());

    expect(refused.status).toBe(202);

    const broken = fakeTransport({
      record_call: () => {
        throw new Error("down");
      },
    });

    const failed = await createTelephony({
      transport: broken.transport,
      provider: provider([{ direction: "in", from: "+1", to: "+2" }]),
    }).webhook(webhook());

    expect(failed.status).toBe(500);
  });
});

describe("dial", () => {
  it("places a call and logs it as ringing", async () => {
    const { transport, call } = fakeTransport(answers);
    const telephony = createTelephony({ transport, provider: provider([]) });

    const dialed = await telephony
      .dial({
        organizationId: "org",
        from: "+14155550100",
        to: "+14155550111",
        subject: { type: "contact", id: "p1" },
      })
      .orThrow();

    expect(dialed.id).toBe("k1");
    expect(call).toHaveBeenLastCalledWith("better_supabase", "log_call", {
      tenant: "org",
      call: {
        provider: "twilio",
        providerCallId: "CA9",
        direction: "out",
        status: "ringing",
        from: "+14155550100",
        to: "+14155550111",
        subjectType: "contact",
        subjectId: "p1",
      },
    });

    await telephony
      .dial({ organizationId: "org", from: "+1", to: "+2" })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith("better_supabase", "log_call", {
      tenant: "org",
      call: {
        provider: "twilio",
        providerCallId: "CA9",
        direction: "out",
        status: "ringing",
        from: "+1",
        to: "+2",
      },
    });
  });

  it("reports a provider that cannot dial, one that fails and a refused log", async () => {
    const { transport } = fakeTransport(answers);

    const none = await createTelephony({ transport }).dial({
      organizationId: "org",
      from: "+1",
      to: "+2",
    });

    expect(none.ok).toBe(false);
    expect(none.error?.hint).toBe("CALL_NO_DIAL");

    const noDial = await createTelephony({
      transport,
      provider: { name: "x", parseWebhook: async () => [] },
    }).dial({ organizationId: "org", from: "+1", to: "+2" });

    expect(noDial.error?.hint).toBe("CALL_NO_DIAL");

    const failed = await createTelephony({
      transport,
      provider: provider([]),
    }).dial({ organizationId: "org", from: "+1", to: "+0" });

    expect(failed.error?.hint).toBe("CALL_DIAL_FAILED");

    const refused = fakeTransport({
      log_call: () => {
        throw new Error("down");
      },
    });

    expect(
      (
        await createTelephony({
          transport: refused.transport,
          provider: provider([]),
        }).dial({ organizationId: "org", from: "+1", to: "+2" })
      ).ok,
    ).toBe(false);
  });

  it("turns a thrown value that is not an Error into the failure text", async () => {
    const { transport } = fakeTransport(answers);

    const odd: TelephonyProvider = {
      name: "x",
      parseWebhook: async () => [],
      dial: async () => {
        // oxlint-disable-next-line typescript/only-throw-error -- a provider may throw anything
        throw "busy";
      },
    };

    const result = await createTelephony({ transport, provider: odd }).dial({
      organizationId: "org",
      from: "+1",
      to: "+2",
    });

    expect(result.error?.message).toBe("busy");
  });
});

describe("the telephony block", () => {
  it("declares its manifest and schemas", () => {
    expect(telephonyBlock.name).toBe("telephony");
    expect(callInputSchema).toBeDefined();
    expect(phoneNumberInputSchema).toBeDefined();
  });

  it("refuses a call with an unknown direction", async () => {
    const { transport } = fakeTransport({
      ...answers,
      get_call: { ...callRow, direction: "sideways" },
    });

    expect((await createTelephony({ transport }).get("k1")).ok).toBe(false);
  });
});

const claims = (
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } => {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "h" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
};

describe("telephony write safety", () => {
  it("sends expectedVersion with a number and a call update", async () => {
    const { transport, call } = fakeTransport(answers);
    const telephony = createTelephony({ transport });
    const seen = Temporal.Instant.from(AT);

    await telephony
      .upsertNumber({
        organizationId: "org",
        number: { id: "n1", label: "Sales", expectedVersion: seen },
      })
      .orThrow();
    await telephony
      .updateCall({ callId: "k1", summary: "Hi", expectedVersion: seen })
      .orThrow();

    expect(call).toHaveBeenCalledWith(
      expect.anything(),
      "upsert_phone_number",
      {
        tenant: "org",
        number: { id: "n1", label: "Sales", expectedVersion: AT },
      },
    );
    expect(call).toHaveBeenCalledWith(expect.anything(), "update_call", {
      call: "k1",
      patch: { expectedVersion: AT, summary: "Hi" },
    });
  });

  it("claims the key of logCall and upsertNumber", async () => {
    const { transport, call } = fakeTransport(answers);
    const claimed = claims("started");
    const telephony = createTelephony({ transport, idempotency: claimed });

    await telephony
      .logCall({
        organizationId: "org",
        call: { direction: "in", from: "+1", to: "+2" },
        idempotencyKey: "k1",
      })
      .orThrow();
    await telephony
      .upsertNumber({
        organizationId: "org",
        number: { e164: "+14155550100", provider: "twilio" },
        idempotencyKey: "k2",
      })
      .orThrow();

    expect(claimed.log).toEqual(["complete", "complete"]);
    expect(call).toHaveBeenCalledTimes(2);
  });

  it("answers a replay without calling the database", async () => {
    const { transport, call } = fakeTransport(answers);

    const telephony = createTelephony({
      transport,
      idempotency: claims("replay", callRow),
    });

    const replayed = await telephony
      .logCall({
        organizationId: "org",
        call: { direction: "in", from: "+1", to: "+2" },
        idempotencyKey: "k1",
      })
      .orThrow();

    expect(replayed.id).toBe("k1");
    expect(call).not.toHaveBeenCalled();
  });

  it("refuses a key without the idempotency option", async () => {
    const { transport } = fakeTransport(answers);
    const telephony = createTelephony({ transport });

    const result = await telephony.logCall({
      organizationId: "org",
      call: { direction: "in", from: "+1", to: "+2" },
      idempotencyKey: "k1",
    });

    expect(result.ok).toBe(false);
  });
});
