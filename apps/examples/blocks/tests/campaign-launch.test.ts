import "temporal-polyfill/global";
import type { CampaignMessage } from "better-supabase/blocks/campaigns";

import { describe, expect, it } from "vitest";

import {
  campaignDesk,
  confirmLaunch,
  prepareLaunch,
} from "../src/campaign-launch.ts";
import { cannedTransport } from "./helpers.ts";

const AT = "2026-01-01T00:00:00Z";

const preview = {
  campaignId: "c1",
  segmentId: "s1",
  subjectType: "contact",
  channel: "email",
  total: 3,
  reachable: 2,
  heldBack: { no_address: 1 },
  sample: [],
};

describe("campaign launch confirmation", () => {
  it("previews, sends a test and launches with the confirmed count", async () => {
    const sent: CampaignMessage[] = [];

    const transport = cannedTransport({
      preview_campaign_audience: () => preview,
      claim_campaign_test_send: () => ({
        campaignId: "c1",
        campaignKey: "spring",
        organizationId: "org",
        channel: "email",
        subjectLine: "Hi {{firstName}}",
        bodyText: "Hello {{firstName}}",
        bodyHtml: null,
        addresses: ["me@example.com"],
      }),
      launch_campaign: (args) =>
        args["confirmed_count"] === 2
          ? {
              id: "c1",
              organizationId: "org",
              key: "spring",
              name: "Spring",
              channel: "email",
              status: "sending",
              bodyText: "Hello",
              throttlePerMinute: 60,
              recipientCount: 2,
              createdAt: AT,
              updatedAt: AT,
            }
          : null,
    });

    const desk = campaignDesk(transport, {
      send: (message) => {
        sent.push(message);

        return Promise.resolve({ provider: "resend", messageId: "m1" });
      },
    });

    const prepared = await prepareLaunch(desk, "c1");

    expect(prepared.preview.reachable).toBe(2);
    expect(prepared.test.sent).toBe(1);
    expect(sent[0]?.subject).toBe("[Test] Hi Test");

    const result = await confirmLaunch(desk, "c1", prepared.preview);

    expect(result.status).toBe("launched");
    expect(transport.calls.at(-1)).toEqual([
      "launch_campaign",
      { campaign: "c1", at: null, confirmed_count: 2 },
    ]);
  });
});
