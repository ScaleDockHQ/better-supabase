import { describe, expect, it } from "vitest";

import type { Message } from "./fake-host.ts";

import {
  bookingPickerView,
  invoiceView,
  viewDocument,
} from "../../../src/mcp/views/index.ts";
import { hostView } from "./fake-host.ts";

const eur = (amount: string) => ({ amount, currency: "EUR" });

const invoice = {
  kind: "invoice",
  identifier: "INV-2026-0042",
  title: "March <img src=x onerror=alert(1)>",
  status: "partially_paid",
  overdue: true,
  issuedOn: "2026-03-02",
  dueOn: "2026-04-01",
  lines: [
    {
      description: "<script>alert(1)</script>",
      quantity: 2,
      unit: "hour",
      unitAmount: eur("9550"),
    },
  ],
  totals: {
    subtotal: eur("19100"),
    taxTotal: eur("4011"),
    total: eur("23111"),
  },
  paidTotal: eur("10000"),
  balance: eur("90071992547409931234"),
};

const result = (structuredContent: unknown, more: Message = {}): Message => ({
  content: [{ type: "text", text: "text for the model" }],
  structuredContent,
  ...more,
});

describe("the view bridge", () => {
  it("initializes before it sends anything else", async () => {
    const view = hostView(invoiceView().html);

    expect(view.posted.map((message) => message["method"])).toEqual([
      "ui/initialize",
    ]);

    await view.ready;

    expect(view.posted.map((message) => message["method"])).toEqual([
      "ui/initialize",
      "ui/notifications/initialized",
      "ui/notifications/size-changed",
    ]);
    expect(view.posted[2]).toMatchObject({
      params: { width: 321, height: 200 },
    });
  });

  it("ignores a message that is not from the host", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;

    await view.send(
      {
        jsonrpc: "2.0",
        method: "ui/notifications/tool-result",
        params: result(invoice),
      },
      { other: "window" },
    );

    expect(view.root.textContent).toBe("");
  });

  it.each([null, "text", { method: "ui/notifications/tool-result" }])(
    "ignores the malformed message %j",
    async (message) => {
      const view = hostView(invoiceView().html);
      await view.ready;
      await view.send(message);

      expect(view.root.textContent).toBe("");
    },
  );

  it("answers a ping and a teardown, and refuses another request", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;

    for (const [id, method] of [
      [7, "ping"],
      [8, "ui/resource-teardown"],
      [9, "tools/list"],
    ]) {
      await view.send({ jsonrpc: "2.0", id, method });
    }

    expect(view.posted.slice(3)).toEqual([
      { jsonrpc: "2.0", id: 7, result: {} },
      { jsonrpc: "2.0", id: 8, result: {} },
      {
        jsonrpc: "2.0",
        id: 9,
        error: { code: -32_601, message: "Method not found" },
      },
    ]);
  });

  it("follows the host's theme, locale and style variables", async () => {
    const view = hostView(invoiceView().html, {
      context: {
        theme: "dark",
        locale: "nl-NL",
        styles: { variables: { "--color-text-primary": "#fff", color: "red" } },
      },
    });

    await view.ready;

    expect(view.document.style).toMatchObject({
      colorScheme: "dark",
      "--color-text-primary": "#fff",
    });
    expect(view.document.style["color"]).toBeUndefined();
    expect(view.document.lang).toBe("nl-NL");
  });

  it("keeps configuration from closing the script element", () => {
    const html = viewDocument({
      title: 'A "title" <b>',
      config: { label: "</script><script>alert(1)</script>" },
      script: "",
    });

    expect(html.match(/<\/script>/g)).toHaveLength(1);
    expect(html).toContain("<title>A &quot;title&quot; &lt;b></title>");
  });
});

describe("invoiceView", () => {
  it("shows the invoice as text, never as markup", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;
    await view.result(result(invoice));

    const text = view.root.textContent;

    expect(text).toContain("Invoice INV-2026-0042");
    expect(text).toContain("<img src=x onerror=alert(1)>");
    expect(text).toContain("<script>alert(1)</script>");
    expect(view.root.all("img")).toEqual([]);
    expect(view.root.all("script")).toEqual([]);
    expect(text).toContain("partially paid, overdue");
    expect(text).toContain("Mar 2, 2026");
    expect(text).toContain("2 hour");
    expect(text).toContain("€95.50");
    expect(text).toContain("€231.11");
  });

  it("keeps every digit of a large amount", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;
    await view.result(result(invoice));

    expect(view.root.textContent).toContain("€900,719,925,474,099,312.34");
  });

  it("uses the currency's minor units and the host's locale", async () => {
    const view = hostView(invoiceView().html, { context: { locale: "de" } });
    await view.ready;

    await view.result(
      result({
        ...invoice,
        paidTotal: { amount: "-1500", currency: "JPY" },
        balance: { amount: "1500", currency: "KWD" },
      }),
    );

    const text = view.root.textContent.replaceAll(/\s/g, " ");

    expect(text).toContain("-1.500 ¥");
    expect(text).toContain("1,500 KWD");
  });

  it("says when the result was cut", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;

    await view.result(
      result(invoice, { _meta: { "com.bettersupabase/cut": ["/lines"] } }),
    );

    expect(view.root.textContent).toContain("Some details were left out");
  });

  it("shows the problem's detail for a failed call", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;

    await view.result(
      result(
        { title: "Not found", detail: "No such invoice" },
        { isError: true },
      ),
    );

    expect(view.root.textContent).toBe("No such invoice");
  });

  it("falls back to the text of a result without data", async () => {
    const view = hostView(invoiceView().html);
    await view.ready;
    await view.result(result(undefined));

    expect(view.root.textContent).toBe("text for the model");
  });

  it("says so when the call is cancelled, in the app's words", async () => {
    const view = hostView(
      invoiceView({
        lang: "nl",
        labels: {
          cancelled: "Niet geladen.",
          overdue: "Te laat",
          statuses: { partially_paid: "Deels betaald" },
        },
      }).html,
    );

    await view.ready;
    await view.result(result(invoice));

    expect(view.root.textContent).toContain("Deels betaald, te laat");

    await view.send({
      jsonrpc: "2.0",
      method: "ui/notifications/tool-cancelled",
      params: { reason: "user" },
    });

    expect(view.root.textContent).toBe("Niet geladen.");
  });
});

const slot = (localStart: string, resourceId = "chair-1") => ({
  resourceId,
  startsAt: `${localStart}Z`,
  endsAt: `${localStart}Z`,
  localStart,
  seats: 1,
  combinedResourceIds: [],
});

const slots = {
  serviceId: "cut",
  slots: [
    slot("2026-03-02T09:00:00"),
    slot("2026-03-02T10:30:00"),
    slot("2026-03-03T09:00:00", "chair-2"),
  ],
};

describe("bookingPickerView", () => {
  const { html } = bookingPickerView({ holdTool: "hold_slot" });
  const calls = { serverTools: {}, updateModelContext: { text: {} } };

  const sent = (posted: readonly Message[], method: string) =>
    posted.filter((message) => message["method"] === method);

  it("groups the times by day", async () => {
    const view = hostView(html, { capabilities: calls });
    await view.ready;
    await view.result(result(slots));

    expect(view.root.all("h2").map((node) => node.textContent)).toEqual([
      "Monday, March 2, 2026",
      "Tuesday, March 3, 2026",
    ]);
    expect(view.root.all("button").at(-1)?.disabled).toBe(true);
  });

  it("books the picked time through the app's tool", async () => {
    const view = hostView(html, { capabilities: calls });
    await view.ready;
    await view.result(result(slots));
    const buttons = view.root.all("button");
    await buttons[1]?.click();

    expect(buttons[1]?.attributes.get("aria-pressed")).toBe("true");
    expect(sent(view.posted, "tools/call")).toEqual([]);

    await buttons.at(-1)?.click();

    expect(sent(view.posted, "tools/call")).toMatchObject([
      {
        params: {
          name: "hold_slot",
          arguments: {
            serviceId: "cut",
            resourceId: "chair-1",
            startsAt: "2026-03-02T10:30:00Z",
          },
        },
      },
    ]);
    expect(view.root.textContent).toContain("Booked.");
    expect(sent(view.posted, "ui/update-model-context")).toHaveLength(1);
    expect(buttons.every((button) => button.disabled)).toBe(true);
  });

  it("shows why the tool refused and lets the user pick again", async () => {
    const view = hostView(html, {
      capabilities: calls,
      answer: () => ({
        result: result({ detail: "Needs an approval" }, { isError: true }),
      }),
    });

    await view.ready;
    await view.result(result(slots));
    const buttons = view.root.all("button");
    await buttons[0]?.click();
    await buttons.at(-1)?.click();

    expect(view.root.textContent).toContain("Needs an approval");
    expect(view.root.textContent).not.toContain("Booked.");
    expect(buttons[0]?.disabled).toBe(false);
    expect(sent(view.posted, "ui/update-model-context")).toEqual([]);
  });

  it("says the booking failed when the host refuses the call", async () => {
    const view = hostView(html, {
      capabilities: calls,
      answer: () => ({ error: { code: -32_000, message: "Denied" } }),
    });

    await view.ready;
    await view.result(result(slots));
    const buttons = view.root.all("button");
    await buttons[0]?.click();
    await buttons.at(-1)?.click();

    expect(view.root.textContent).toContain("The booking did not go through.");
  });

  it("only tells the model the time on a host without tool calls", async () => {
    const view = hostView(html, {
      capabilities: { updateModelContext: { text: {} } },
    });

    await view.ready;
    await view.result(result(slots));
    const buttons = view.root.all("button");

    expect(buttons).toHaveLength(3);

    await buttons[2]?.click();

    expect(view.root.textContent).toContain("Ask the assistant");
    expect(sent(view.posted, "tools/call")).toEqual([]);
    expect(
      JSON.stringify(sent(view.posted, "ui/update-model-context")),
    ).toContain("Nothing is booked yet");
  });

  it("says when nothing is free", async () => {
    const view = hostView(html);
    await view.ready;
    await view.result(result({ serviceId: "cut", slots: [] }));

    expect(view.root.textContent).toContain("There are no free times");
  });

  it("shows a failed call", async () => {
    const view = hostView(html);
    await view.ready;
    await view.result(result({ detail: "Forbidden" }, { isError: true }));

    expect(view.root.textContent).toBe("Forbidden");
  });
});
