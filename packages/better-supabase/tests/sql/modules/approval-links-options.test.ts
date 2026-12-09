import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const WHERE = "blocks.approvals.options.emailLinks";

const render = (emailLinks: unknown): unknown =>
  renderBlocks(["approvals"], {
    modules: { approvals: { options: { emailLinks } } },
  });

const rule = (extra: Record<string, unknown> = {}): unknown => ({
  stepUp: { "invoice.pay": { amountKey: "amount", threshold: 1, ...extra } },
});

describe("approval link config errors", () => {
  it.each([
    [3, `${WHERE} must be an object`],
    [[], `${WHERE} must be an object`],
    [{ expiresIn: "soon" }, `${WHERE}.expiresIn must look like "3 days"`],
    [
      { stepUp: { Bad: { amountKey: "amount", threshold: 1 } } },
      `${WHERE}.stepUp.Bad: the key is "<subject type>.<action>"`,
    ],
    [
      rule({ amountKey: "a b" }),
      `${WHERE}.stepUp.invoice.pay needs an amountKey and a threshold of 0 or more`,
    ],
    [
      rule({ amountKey: 3 }),
      `${WHERE}.stepUp.invoice.pay needs an amountKey and a threshold of 0 or more`,
    ],
    [
      rule({ threshold: -1 }),
      `${WHERE}.stepUp.invoice.pay needs an amountKey and a threshold of 0 or more`,
    ],
    [
      rule({ threshold: Number.NaN }),
      `${WHERE}.stepUp.invoice.pay needs an amountKey and a threshold of 0 or more`,
    ],
    [
      rule({ threshold: "5" }),
      `${WHERE}.stepUp.invoice.pay needs an amountKey and a threshold of 0 or more`,
    ],
    [
      rule({ within: "a while" }),
      `${WHERE}.stepUp.invoice.pay.within must look like "10 minutes"`,
    ],
  ])("refuses %j", (value, message) => {
    expect(() => render(value)).toThrow(message);
  });

  it("renders a lifetime and a step-up per kind", () => {
    const files = renderBlocks(["approvals"], {
      modules: {
        approvals: {
          options: {
            emailLinks: {
              expiresIn: "5 days",
              stepUp: {
                "invoice.pay": {
                  amountKey: "amount",
                  threshold: 1000,
                  within: "2 hours",
                },
                "invoice.wire": { amountKey: "total", threshold: 0, mfa: true },
              },
            },
          },
        },
      },
    });

    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("'5 days'");
    expect(sql).toContain("when 'invoice.pay' then interval '2 hours'");
    expect(sql).toContain("when 'invoice.wire' then true");
    expect(sql).toContain("coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'");
  });

  it("asks the mfa block when it is installed", () => {
    const files = renderBlocks(["approvals", "mfa"], {
      modules: { approvals: { options: { emailLinks: rule({ mfa: true }) } } },
    });

    expect(files.map((file) => file.contents).join("\n")).toContain(
      "better_supabase.mfa_satisfied()",
    );
  });

  it("renders over an app table without the optional columns", () => {
    const files = renderBlocks(["approvals"], {
      ownTables: { "public.approval_requests": "app.sql" },
      modules: {
        approvals: {
          tables: { requests: "public.approval_requests" },
          columns: {
            requests: {
              policy: null,
              step: null,
              reason: null,
              payload: null,
              expiresAt: null,
              fingerprint: null,
              consumedAt: null,
            },
          },
          options: {
            policies: {
              invoice: { pay: { steps: [{ approvers: { role: "admin" } }] } },
            },
            emailLinks: {
              stepUp: { "invoice.pay": { amountKey: "amount", threshold: 10 } },
            },
          },
        },
      },
    });

    const sql = files
      .filter((file) => file.module === "approvals")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("issue_approval_link");
    expect(sql).toContain("null::text ~");
    expect(sql).toContain("'payload', null::jsonb");
    expect(sql).not.toContain('v_req."expires_at"');
  });
});
