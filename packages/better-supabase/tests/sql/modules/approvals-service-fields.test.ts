import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const LAYOUT = {
  appColumns: {
    "better_supabase.approval_requests": [
      { name: "agent_run_id", type: "uuid" },
      { name: "source", type: "text" },
    ],
  },
} as const;

const render = (serviceFields?: readonly string[]): string =>
  renderBlocks(["approvals"], {
    ...LAYOUT,
    modules: {
      approvals: {
        options: serviceFields === undefined ? {} : { serviceFields },
      },
    },
  })
    .map((file) => file.contents)
    .join("\n");

describe("approvals serviceFields", () => {
  it("refuses service-only fields from other callers", () => {
    expect(render(["agent_run_id"])).toContain(
      "if not v_service and coalesce(request_approval.fields, '{}'::jsonb) ?| array['agent_run_id']::text[] then",
    );
  });

  it("adds no check by default", () => {
    expect(render()).not.toContain("only the service role sets %");
  });

  it("refuses a name that is not an app column", () => {
    expect(() => render(["nope"])).toThrow(
      "blocks.approvals.options.serviceFields: nope is not a column the app adds",
    );
  });
});
