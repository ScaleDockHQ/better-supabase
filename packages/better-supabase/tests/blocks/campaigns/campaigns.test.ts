import { describe, expect, it } from "vitest";

import type {
  CampaignMessage,
  CampaignSender,
} from "../../../src/blocks/campaigns/index.ts";

import {
  campaignInputSchema,
  createCampaigns,
  campaignsBlock,
} from "../../../src/blocks/campaigns/index.ts";
import { openUnsubscribeToken } from "../../../src/blocks/notifications/unsubscribe.ts";
import { fakeTransport } from "../inbox/fixtures.ts";

const AT = "2026-01-01T00:00:00Z";
const SECRET = "0123456789abcdef0123456789abcdef";

const campaignRow = {
  id: "c1",
  organizationId: "org",
  key: "spring",
  name: "Spring",
  channel: "email",
  status: "draft",
  segmentId: "s1",
  subjectType: null,
  subjectLine: "Hi {{firstName}}",
  bodyText: "Hello {{firstName}} {{unsubscribeUrl}}",
  bodyHtml: "<p>Hello {{firstName}}</p>",
  templateId: null,
  consentPurpose: "marketing_email",
  throttlePerMinute: 60,
  scheduledAt: null,
  launchedAt: AT,
  completedAt: null,
  recipientCount: 2,
  createdBy: null,
  createdAt: AT,
  updatedAt: AT,
};

const recipientRow = {
  id: "r1",
  campaignId: "c1",
  subjectType: "contact",
  subjectId: "p1",
  address: "a@example.com",
  status: "sent",
  reason: null,
  provider: "resend",
  providerMessageId: "m1",
  error: null,
  sentAt: AT,
  openedAt: AT,
  clickedAt: null,
  repliedAt: null,
};

const suppressionRow = {
  id: "x1",
  organizationId: "org",
  channel: "*",
  address: "a@example.com",
  reason: "manual",
  source: null,
  campaignId: null,
  createdAt: AT,
};

const claimRow = {
  ...recipientRow,
  status: "sending",
  channel: "email",
  campaignKey: "spring",
  organizationId: "org",
  subjectLine: "Hi {{firstName}}",
  bodyText: "Hello {{firstName}} <b> {{unsubscribeUrl}}",
  bodyHtml: "<p>Hello {{firstName}}</p>",
  variables: { firstName: "A&B" },
};

const conversionRow = {
  id: "v1",
  campaignId: "c1",
  recipientId: "r1",
  subjectType: "contact",
  subjectId: "p1",
  reference: "o1",
  value: 4900,
  currency: "EUR",
  occurredAt: AT,
};

const answers = {
  upsert_campaign: campaignRow,
  get_campaign: campaignRow,
  launch_campaign: { ...campaignRow, status: "sending" },
  cancel_campaign: { ...campaignRow, status: "cancelled" },
  campaign_stats: {
    campaignId: "c1",
    status: "sent",
    recipients: 2,
    byStatus: { sent: 2 },
    opened: 1,
    clicked: 0,
    replied: 0,
    conversions: 1,
    conversionValue: { EUR: 4900 },
  },
  list_campaign_recipients: [recipientRow],
  add_campaign_suppression: suppressionRow,
  remove_campaign_suppression: true,
  list_campaign_suppressions: [
    { ...suppressionRow, channel: "sms", source: "api", campaignId: "c1" },
  ],
  record_campaign_conversion: conversionRow,
  record_campaign_feedback: recipientRow,
  unsubscribe_campaign_address: suppressionRow,
};

describe("createCampaigns", () => {
  it("saves, reads and drives a campaign", async () => {
    const { transport, call } = fakeTransport(answers);
    const campaigns = createCampaigns({ transport });

    const saved = await campaigns
      .upsert({
        organizationId: "org",
        campaign: {
          key: "spring",
          scheduledAt: Temporal.Instant.from(AT),
          segmentId: "s1",
        },
      })
      .orThrow();

    expect(saved).toMatchObject({
      id: "c1",
      channel: "email",
      status: "draft",
      subjectType: undefined,
      templateId: undefined,
      scheduledAt: undefined,
      launchedAt: Temporal.Instant.from(AT),
      throttlePerMinute: 60,
      consentPurpose: "marketing_email",
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "upsert_campaign",
      {
        tenant: "org",
        campaign: { key: "spring", segmentId: "s1", scheduledAt: AT },
      },
    );

    await campaigns
      .upsert({ organizationId: "org", campaign: { name: "Spring" } })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "upsert_campaign",
      { tenant: "org", campaign: { name: "Spring" } },
    );

    expect((await campaigns.get("c1").orThrow()).key).toBe("spring");
    expect(
      (await campaigns.launch({ campaignId: "c1" }).orThrow()).status,
    ).toBe("sending");
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "launch_campaign",
      { campaign: "c1", at: null, confirmed_count: null },
    );

    await campaigns
      .launch({ campaignId: "c1", at: Temporal.Instant.from(AT) })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "launch_campaign",
      { campaign: "c1", at: AT, confirmed_count: null },
    );
    expect((await campaigns.cancel("c1").orThrow()).status).toBe("cancelled");
    expect(await campaigns.stats("c1").orThrow()).toEqual({
      campaignId: "c1",
      status: "sent",
      recipients: 2,
      byStatus: { sent: 2 },
      opened: 1,
      clicked: 0,
      replied: 0,
      conversions: 1,
      conversionValue: { EUR: 4900 },
    });

    const recipients = await campaigns
      .recipients({ campaignId: "c1", status: "sent", after: "r0", limit: 5 })
      .orThrow();

    expect(recipients[0]).toMatchObject({
      address: "a@example.com",
      reason: undefined,
      providerMessageId: "m1",
      openedAt: Temporal.Instant.from(AT),
      clickedAt: undefined,
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "list_campaign_recipients",
      { campaign: "c1", status: "sent", max_count: 5, after: "r0" },
    );

    await campaigns.recipients({ campaignId: "c1" }).orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "list_campaign_recipients",
      { campaign: "c1", status: null, max_count: null, after: null },
    );
  });

  it("previews the audience, launches with a confirmed count and asks for approval", async () => {
    const { transport, call } = fakeTransport({
      ...answers,
      preview_campaign_audience: {
        campaignId: "c1",
        segmentId: "s1",
        subjectType: "contact",
        channel: "email",
        total: 3,
        reachable: 1,
        heldBack: { no_address: 1, no_consent: 1 },
        sample: [
          {
            subjectType: "contact",
            subjectId: "p1",
            address: "a@example.com",
            reason: null,
          },
          {
            subjectType: "contact",
            subjectId: "p2",
            address: null,
            reason: "no_address",
          },
        ],
      },
      request_campaign_launch_approval: {
        id: "q1",
        status: "pending",
        action: "launch",
      },
    });

    const campaigns = createCampaigns({ transport });

    const preview = await campaigns
      .previewAudience({ campaignId: "c1", sample: 2, refresh: true })
      .orThrow();

    expect(preview).toEqual({
      campaignId: "c1",
      segmentId: "s1",
      subjectType: "contact",
      channel: "email",
      total: 3,
      reachable: 1,
      heldBack: { no_address: 1, no_consent: 1 },
      sample: [
        {
          subjectType: "contact",
          subjectId: "p1",
          address: "a@example.com",
          reason: undefined,
        },
        {
          subjectType: "contact",
          subjectId: "p2",
          address: undefined,
          reason: "no_address",
        },
      ],
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "preview_campaign_audience",
      { campaign: "c1", sample_size: 2, refresh: true },
    );

    await campaigns.previewAudience({ campaignId: "c1" }).orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "preview_campaign_audience",
      { campaign: "c1", sample_size: null, refresh: false },
    );

    await campaigns
      .launch({ campaignId: "c1", confirmedCount: preview.reachable })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "launch_campaign",
      { campaign: "c1", at: null, confirmed_count: 1 },
    );

    expect(
      await campaigns
        .requestLaunchApproval({
          campaignId: "c1",
          confirmedCount: 1,
          reason: "Spring sale",
        })
        .orThrow(),
    ).toEqual({ id: "q1", status: "pending" });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "request_campaign_launch_approval",
      { campaign: "c1", confirmed_count: 1, reason: "Spring sale" },
    );
  });

  it("sends a test marked as one, without an unsubscribe token", async () => {
    const testRow = {
      campaignId: "c1",
      campaignKey: "spring",
      organizationId: "org",
      channel: "email",
      subjectLine: "Hi {{firstName}}",
      bodyText: "Hello {{firstName}} {{unsubscribeUrl}}",
      bodyHtml: null,
      addresses: ["me@example.com", "boom@example.com"],
    };

    const { transport, call } = fakeTransport({
      ...answers,
      claim_campaign_test_send: testRow,
    });

    const sent: CampaignMessage[] = [];

    const sender: CampaignSender = {
      send: (message) => {
        sent.push(message);

        return message.to === "boom@example.com"
          ? Promise.reject(new Error("bounced"))
          : Promise.resolve({ provider: "resend", messageId: "t1" });
      },
    };

    const campaigns = createCampaigns({
      transport,
      sender,
      unsubscribe: {
        url: "https://app.example.com/unsubscribe",
        secret: SECRET,
      },
    });

    const report = await campaigns
      .testSend({
        campaignId: "c1",
        to: ["me@example.com", "boom@example.com"],
        variables: { firstName: "Ada" },
      })
      .orThrow();

    expect(report).toEqual({
      sent: 1,
      failed: 1,
      results: [
        {
          to: "me@example.com",
          delivery: { provider: "resend", messageId: "t1" },
        },
        { to: "boom@example.com", error: "bounced" },
      ],
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "claim_campaign_test_send",
      { campaign: "c1", addresses: ["me@example.com", "boom@example.com"] },
    );
    expect(sent[0]).toMatchObject({
      recipientId: "",
      to: "me@example.com",
      subject: "[Test] Hi Ada",
      text: "Hello Ada https://app.example.com/unsubscribe",
      headers: {},
      test: true,
    });
    expect(call).not.toHaveBeenCalledWith(
      "better_supabase",
      "record_campaign_delivery",
      expect.anything(),
    );

    await campaigns.testSend({ campaignId: "c1" }).orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "claim_campaign_test_send",
      { campaign: "c1", addresses: null },
    );

    const unsent = await createCampaigns({ transport }).testSend({
      campaignId: "c1",
    });

    expect(unsent.ok).toBe(false);
    expect(unsent.ok ? undefined : unsent.error.hint).toBe(
      "CAMPAIGN_NO_SENDER",
    );
  });

  it("manages suppressions and records conversions and feedback", async () => {
    const { transport, call } = fakeTransport({
      ...answers,
      record_campaign_conversion: (args: Record<string, unknown>) =>
        args["reference"] === "none" ? null : conversionRow,
      record_campaign_feedback: (args: Record<string, unknown>) =>
        args["message_id"] === "none" ? null : recipientRow,
    });

    const campaigns = createCampaigns({ transport });

    const added = await campaigns
      .addSuppression({ organizationId: "org", address: "a@example.com" })
      .orThrow();

    expect(added).toMatchObject({
      channel: "*",
      reason: "manual",
      source: undefined,
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "add_campaign_suppression",
      {
        tenant: "org",
        address: "a@example.com",
        channel: "*",
        reason: "manual",
        source: null,
      },
    );

    await campaigns
      .addSuppression({
        organizationId: "org",
        address: "b@example.com",
        channel: "sms",
        reason: "bounce",
        source: "import",
      })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "add_campaign_suppression",
      {
        tenant: "org",
        address: "b@example.com",
        channel: "sms",
        reason: "bounce",
        source: "import",
      },
    );
    expect(await campaigns.removeSuppression("x1").orThrow()).toBe(true);

    const listed = await campaigns
      .suppressions({
        organizationId: "org",
        channel: "sms",
        address: "a",
        after: "x0",
        limit: 3,
      })
      .orThrow();

    expect(listed[0]).toMatchObject({
      channel: "sms",
      source: "api",
      campaignId: "c1",
    });

    await campaigns.suppressions({ organizationId: "org" }).orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "list_campaign_suppressions",
      {
        tenant: "org",
        channel: null,
        address: null,
        max_count: null,
        after: null,
      },
    );

    const conversion = await campaigns
      .recordConversion({
        organizationId: "org",
        subject: { type: "contact", id: "p1" },
        reference: "o1",
        value: 4900,
        currency: "EUR",
        campaignKey: "spring",
        windowDays: 7,
        detail: { order: 1 },
      })
      .orThrow();

    expect(conversion).toMatchObject({
      value: 4900,
      currency: "EUR",
      occurredAt: Temporal.Instant.from(AT),
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_conversion",
      {
        tenant: "org",
        subject_type: "contact",
        subject_id: "p1",
        reference: "o1",
        value: 4900,
        currency: "EUR",
        campaign_key: "spring",
        window_days: 7,
        detail: { order: 1 },
      },
    );
    expect(
      await campaigns
        .recordConversion({
          organizationId: "org",
          subject: { type: "contact", id: "p1" },
          reference: "none",
        })
        .orThrow(),
    ).toBeUndefined();
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_conversion",
      {
        tenant: "org",
        subject_type: "contact",
        subject_id: "p1",
        reference: "none",
        value: null,
        currency: null,
        campaign_key: null,
        window_days: null,
        detail: {},
      },
    );

    expect(
      (
        await campaigns
          .recordFeedback({
            provider: "resend",
            messageId: "m1",
            kind: "bounce",
            detail: { a: 1 },
          })
          .orThrow()
      )?.id,
    ).toBe("r1");
    expect(
      await campaigns
        .recordFeedback({ provider: "resend", messageId: "none", kind: "open" })
        .orThrow(),
    ).toBeUndefined();
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_feedback",
      { provider: "resend", message_id: "none", kind: "open", detail: {} },
    );
  });

  it("takes a Resend suppression and a one-click unsubscribe", async () => {
    const { transport, call } = fakeTransport({
      ...answers,
      record_campaign_feedback: (args: Record<string, unknown>) =>
        args["message_id"] === "m1" ? recipientRow : null,
    });

    const campaigns = createCampaigns({ transport });

    expect(
      await campaigns
        .suppress({
          address: "a@example.com",
          reason: "bounce",
          provider: "resend",
          detail: { emailId: "m1" },
        })
        .orThrow(),
    ).toBe(true);
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_feedback",
      {
        provider: "resend",
        message_id: "m1",
        kind: "bounce",
        detail: { emailId: "m1" },
      },
    );
    expect(
      await campaigns
        .suppress({
          address: "a@example.com",
          reason: "complaint",
          detail: { emailId: "m1" },
        })
        .orThrow(),
    ).toBe(true);
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_feedback",
      {
        provider: "resend",
        message_id: "m1",
        kind: "complaint",
        detail: { emailId: "m1" },
      },
    );
    expect(
      await campaigns
        .suppress({
          address: "a@example.com",
          reason: "bounce",
          detail: { emailId: "gone" },
        })
        .orThrow(),
    ).toBe(false);
    expect(
      await campaigns
        .suppress({ address: "a@example.com", reason: "bounce" })
        .orThrow(),
    ).toBe(false);
    expect(
      await campaigns
        .suppress({
          address: "a@example.com",
          reason: "manual",
          detail: { emailId: "m1" },
        })
        .orThrow(),
    ).toBe(false);

    expect(
      await campaigns
        .unsubscribe({
          address: "a@example.com",
          tenant: "org",
          list: "campaign:c1",
        })
        .orThrow(),
    ).toBe(true);
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "unsubscribe_campaign_address",
      {
        tenant: "org",
        address: "a@example.com",
        channel: "email",
        campaign: "c1",
        source: "unsubscribe",
      },
    );

    await campaigns
      .unsubscribe({ address: "+1", tenant: "org", channel: "sms" })
      .orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "unsubscribe_campaign_address",
      {
        tenant: "org",
        address: "+1",
        channel: "sms",
        campaign: null,
        source: "unsubscribe",
      },
    );

    const refused = await campaigns.unsubscribe({ address: "a@example.com" });

    expect(refused.ok).toBe(false);
    expect(refused.error?.hint).toBe("CAMPAIGN_UNSUBSCRIBE_INVALID");
  });
});

describe("campaigns page and rows", () => {
  it("maps the rows of a page and refuses an unknown channel", async () => {
    const { transport } = fakeTransport({
      ...answers,
      page_campaigns: {
        items: [campaignRow, { ...campaignRow, id: "c2", channel: "fax" }],
        hasMore: false,
        nextCursor: null,
      },
    });

    const campaigns = createCampaigns({ transport });
    const page = await campaigns.page({ organizationId: "org" });

    expect(page.ok).toBe(false);

    const { transport: good } = fakeTransport({
      ...answers,
      page_campaigns: {
        items: [campaignRow],
        hasMore: false,
        nextCursor: null,
      },
    });

    const ok = await createCampaigns({ transport: good })
      .page({ organizationId: "org" })
      .orThrow();

    expect(ok.items.map((campaign) => campaign.id)).toEqual(["c1"]);
  });
});

describe("dispatch", () => {
  const options = {
    unsubscribe: {
      url: "https://app.example.com/unsubscribe",
      secret: SECRET,
      mailto: "mailto:u@example.com",
    },
  };

  it("renders each claimed recipient, sends it and records the outcome", async () => {
    const sent: CampaignMessage[] = [];

    const sender: CampaignSender = {
      send: async (message) => {
        sent.push(message);

        return { provider: "resend", messageId: `id-${message.recipientId}` };
      },
    };

    const { transport, call } = fakeTransport({
      ...answers,
      claim_campaign_batch: [claimRow],
      record_campaign_delivery: true,
    });

    const campaigns = createCampaigns({ transport, sender, ...options });

    const report = await campaigns
      .dispatch({ campaignId: "c1", limit: 10 })
      .orThrow();

    expect(report).toEqual({ claimed: 1, sent: 1, failed: 0 });
    expect(call).toHaveBeenCalledWith(
      "better_supabase",
      "claim_campaign_batch",
      { campaign: "c1", max_count: 10 },
    );

    const [message] = sent;

    expect(message).toMatchObject({
      recipientId: "r1",
      campaignKey: "spring",
      channel: "email",
      to: "a@example.com",
      subject: "Hi A&B",
      html: "<p>Hello A&amp;B</p>",
    });
    expect(message?.text).toMatch(
      /^Hello A&B <b> https:\/\/app\.example\.com\/unsubscribe\?token=/u,
    );
    expect(message?.headers["List-Unsubscribe-Post"]).toBe(
      "List-Unsubscribe=One-Click",
    );

    const url = new URL(message?.text.split(" ").at(-1) ?? "");

    const scope = await openUnsubscribeToken(
      SECRET,
      url.searchParams.get("token") ?? "",
    );

    expect(scope).toMatchObject({
      address: "a@example.com",
      channel: "email",
      tenant: "org",
      list: "campaign:c1",
    });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_delivery",
      {
        recipient: "r1",
        status: "sent",
        provider_message_id: "id-r1",
        provider: "resend",
        error: null,
      },
    );
  });

  it("sends an sms without unsubscribe headers and marks a failing send failed", async () => {
    const sender: CampaignSender = {
      send: async (message) => {
        if (message.to === "boom") {
          throw new Error("provider down");
        }

        if (message.to === "weird") {
          // oxlint-disable-next-line typescript/only-throw-error -- a sender may throw anything
          throw "text";
        }

        return { provider: "twilio", messageId: "t1" };
      },
    };

    const sms = {
      ...claimRow,
      channel: "sms",
      subjectLine: null,
      bodyHtml: null,
      variables: {},
    };

    const { transport, call } = fakeTransport({
      claim_campaign_batch: [
        { ...sms, address: "+1" },
        { ...sms, id: "r2", address: "boom" },
        { ...sms, id: "r3", address: "weird" },
      ],
      record_campaign_delivery: true,
    });

    const report = await createCampaigns({ transport, sender })
      .dispatch()
      .orThrow();

    expect(report).toEqual({ claimed: 3, sent: 1, failed: 2 });
    expect(call).toHaveBeenCalledWith(
      "better_supabase",
      "claim_campaign_batch",
      { campaign: null, max_count: null },
    );
    expect(call).toHaveBeenCalledWith(
      "better_supabase",
      "record_campaign_delivery",
      {
        recipient: "r2",
        status: "failed",
        provider_message_id: null,
        provider: null,
        error: "provider down",
      },
    );
    expect(call).toHaveBeenCalledWith(
      "better_supabase",
      "record_campaign_delivery",
      {
        recipient: "r3",
        status: "failed",
        provider_message_id: null,
        provider: null,
        error: "text",
      },
    );
  });

  it("fails an email without unsubscribe options and refuses to run without a sender", async () => {
    const sender: CampaignSender = {
      send: async () => ({ provider: "x", messageId: "y" }),
    };

    const { transport, call } = fakeTransport({
      claim_campaign_batch: [claimRow],
      record_campaign_delivery: true,
    });

    const report = await createCampaigns({ transport, sender })
      .dispatch()
      .orThrow();

    expect(report).toEqual({ claimed: 1, sent: 0, failed: 1 });
    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "record_campaign_delivery",
      {
        recipient: "r1",
        status: "failed",
        provider_message_id: null,
        provider: null,
        error: "CAMPAIGN_NO_UNSUBSCRIBE",
      },
    );

    const none = await createCampaigns({ transport }).dispatch();

    expect(none.ok).toBe(false);
    expect(none.error?.hint).toBe("CAMPAIGN_NO_SENDER");
  });

  it("stops and reports an error from the claim or the record", async () => {
    const sender: CampaignSender = {
      send: async () => ({ provider: "x", messageId: "y" }),
    };

    const claimFails = fakeTransport({
      claim_campaign_batch: () => {
        throw new Error("down");
      },
    });

    expect(
      (
        await createCampaigns({
          transport: claimFails.transport,
          sender,
        }).dispatch()
      ).ok,
    ).toBe(false);

    const recordFails = fakeTransport({
      claim_campaign_batch: [claimRow],
      record_campaign_delivery: () => {
        throw new Error("down");
      },
    });

    expect(
      (
        await createCampaigns({
          transport: recordFails.transport,
          sender,
          ...options,
        }).dispatch()
      ).ok,
    ).toBe(false);
  });
});

describe("the campaigns block", () => {
  it("declares its manifest, schedule and input schema", () => {
    expect(campaignsBlock.name).toBe("campaigns");
    expect(campaignsBlock.schedules.map((schedule) => schedule.runs)).toEqual([
      "dispatch()",
    ]);
    expect(campaignInputSchema).toBeDefined();
  });
});
