import { describe, expect, it } from "vitest";

import type {
  Letterhead,
  PdfRenderInput,
  PrintFormat,
} from "../../../src/blocks/print-formats/index.ts";

import {
  browserRenderer,
  composeHtml,
  escapeHtml,
  hashBytes,
  httpRenderer,
  pageRule,
  reactPdfRenderer,
} from "../../../src/blocks/print-formats/index.ts";

const AT = Temporal.Instant.from("2026-10-22T10:00:00Z");

const FORMAT: PrintFormat = {
  id: "f1",
  organizationId: "org-1",
  documentType: "invoice",
  name: "default",
  paper: "Letter",
  orientation: "landscape",
  margins: { top: 10, right: 11, bottom: 12, left: 13 },
  version: 1,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const HEAD: Letterhead = {
  id: "h1",
  organizationId: "org-1",
  name: "default",
  logoPath: "logos/a<b>.png",
  senderName: "Acme & Sons",
  address: "Main St 1\n\n10115 Berlin",
  registration: "HRB 1",
  taxId: "DE1",
  bank: "IBAN DE00",
  footer: "Thanks",
  version: 1,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

describe("escapeHtml", () => {
  it("escapes the five HTML characters", () => {
    expect(escapeHtml(`<a href="x">'&'</a>`)).toBe(
      "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;",
    );
  });
});

describe("pageRule", () => {
  it("writes the paper, orientation and margins in millimetres", () => {
    expect(pageRule(FORMAT)).toBe(
      "@page { size: Letter landscape; margin: 10mm 11mm 12mm 13mm; }",
    );
  });
});

describe("composeHtml", () => {
  it("lays the body between the letterhead and its footer", () => {
    const html = composeHtml({
      body: "<p>Invoice 1</p>",
      format: { ...FORMAT, css: "h1{}</style><script>x</script>" },
      letterhead: HEAD,
      locale: 'de"DE',
      title: "Invoice <1>",
      logoSrc: (path) => `https://files.test/${path}`,
    });

    expect(html).toContain('<html lang="de&quot;DE">');
    expect(html).toContain("<title>Invoice &lt;1&gt;</title>");
    expect(html).toContain(
      "<strong>Acme &amp; Sons</strong><br>Main St 1<br>10115 Berlin",
    );
    expect(html).toContain('src="https://files.test/logos/a&lt;b&gt;.png"');
    expect(html).toContain("<main><p>Invoice 1</p></main>");
    expect(html).toContain(
      "HRB 1 &middot; DE1 &middot; IBAN DE00 &middot; Thanks",
    );
    expect(html).toContain("h1{}<\\/style><script>x</script>");
    expect(html.match(/<\/style>/g)).toHaveLength(1);
  });

  it("leaves out a logo with no resolver and a footer with no content", () => {
    const html = composeHtml({
      body: "x",
      format: FORMAT,
      letterhead: {
        id: HEAD.id,
        organizationId: HEAD.organizationId,
        name: HEAD.name,
        version: 1,
        active: true,
        createdAt: AT,
        updatedAt: AT,
      },
    });

    expect(html).not.toContain("<img");
    expect(html).not.toContain('bsb-footer">');
    expect(html).not.toContain("lang=");
  });

  it("works without a letterhead, and is deterministic", () => {
    const input = { body: "<p>x</p>", format: FORMAT };

    expect(composeHtml(input)).toBe(composeHtml(input));
    expect(composeHtml(input)).not.toContain("<header");
  });
});

describe("hashBytes", () => {
  it("hashes bytes as SHA-256 hex", async () => {
    expect(await hashBytes(new TextEncoder().encode("abc"))).toBe(
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
  });
});

const INPUT: PdfRenderInput = {
  html: "<p>x</p>",
  paper: "A4",
  orientation: "portrait",
  margins: { top: 1, right: 2, bottom: 3, left: 4 },
  document: { type: "invoice", id: "d1" },
  format: FORMAT,
  letterhead: undefined,
  body: "<p>x</p>",
  locale: undefined,
};

describe("browserRenderer", () => {
  it("renders through a page and closes it", async () => {
    const events: string[] = [];
    const pdf = new Uint8Array([1, 2, 3]);

    const renderer = browserRenderer({
      newPage: () =>
        Promise.resolve({
          setContent: (html: string) => {
            events.push(`content ${html}`);

            return Promise.resolve();
          },
          pdf: (options) => {
            events.push(
              `pdf ${String(options.format)} ${String(options.landscape)} ${options.margin?.left ?? ""}`,
            );

            return Promise.resolve(pdf);
          },
          close: () => {
            events.push("close");

            return Promise.resolve();
          },
        }),
    });

    expect(renderer.name).toBe("browser");
    expect(await renderer.render(INPUT)).toBe(pdf);
    expect(events).toEqual(["content <p>x</p>", "pdf A4 false 4mm", "close"]);
  });

  it("closes the page when the render fails", async () => {
    let closed = false;

    const renderer = browserRenderer(
      {
        newPage: () =>
          Promise.resolve({
            setContent: () => Promise.reject(new Error("boom")),
            pdf: () => Promise.resolve(new Uint8Array()),
            close: () => {
              closed = true;

              return Promise.resolve();
            },
          }),
      },
      "chromium",
    );

    await expect(renderer.render(INPUT)).rejects.toThrow("boom");
    expect(closed).toBe(true);
    expect(renderer.name).toBe("chromium");
  });
});

describe("reactPdfRenderer", () => {
  it("builds the element from the input and renders it", async () => {
    const renderer = reactPdfRenderer({
      document: (input) => ({ body: input.body }),
      renderToBuffer: (element) =>
        Promise.resolve(new TextEncoder().encode(JSON.stringify(element))),
    });

    const pdf = await renderer.render(INPUT);

    expect(renderer.name).toBe("react-pdf");
    expect(new TextDecoder().decode(pdf)).toBe('{"body":"<p>x</p>"}');
  });

  it("takes a name", () => {
    const renderer = reactPdfRenderer({
      document: () => null,
      renderToBuffer: () => Promise.resolve(new Uint8Array()),
      name: "pdf",
    });

    expect(renderer.name).toBe("pdf");
  });
});

describe("httpRenderer", () => {
  it("posts the page as JSON and returns the bytes", async () => {
    const seen: { url: string; body: string; type: string | undefined }[] = [];

    const renderer = httpRenderer({
      url: "https://pdf.test/render",
      headers: { authorization: "Bearer t" },
      fetch: (url, init) => {
        seen.push({ url, body: init.body, type: init.headers["content-type"] });

        return Promise.resolve({
          ok: true,
          status: 200,
          arrayBuffer: () => Promise.resolve(new Uint8Array([9, 8]).buffer),
        });
      },
    });

    const pdf = await renderer.render(INPUT);

    expect([...pdf]).toEqual([9, 8]);
    expect(renderer.name).toBe("http");
    expect(seen[0]?.type).toBe("application/json");
    expect(JSON.parse(seen[0]?.body ?? "")).toEqual({
      html: "<p>x</p>",
      paper: "A4",
      orientation: "portrait",
      margins: { top: 1, right: 2, bottom: 3, left: 4 },
    });
  });

  it("fails on a bad status", async () => {
    const renderer = httpRenderer({
      url: "https://pdf.test/render",
      name: "gotenberg",
      fetch: () =>
        Promise.resolve({
          ok: false,
          status: 502,
          arrayBuffer: () => Promise.resolve(new ArrayBuffer(0)),
        }),
    });

    await expect(renderer.render(INPUT)).rejects.toThrow("502");
    expect(renderer.name).toBe("gotenberg");
  });

  it("uses the global fetch by default", async () => {
    const original = globalThis.fetch;

    globalThis.fetch = () => Promise.resolve(new Response(new Uint8Array([5])));

    try {
      const renderer = httpRenderer({ url: "https://pdf.test/render" });

      expect([...(await renderer.render(INPUT))]).toEqual([5]);
    } finally {
      globalThis.fetch = original;
    }
  });
});
