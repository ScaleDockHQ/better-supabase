import { describe, expect, it } from "vitest";

import type { PublishedContentEntry } from "../../../src/blocks/content/content.ts";

import { jsonLdScript } from "../../../src/blocks/content/json-ld.ts";
import {
  articleJsonLd,
  breadcrumbJsonLd,
  SITEMAP_MAX_URL_LENGTH,
  sitemapChunks,
  sitemapIndexXml,
  sitemapXml,
} from "../../../src/blocks/content/seo.ts";

const entry = (
  patch: Partial<PublishedContentEntry> = {},
): PublishedContentEntry => ({
  id: "e-1",
  type: "post",
  locale: "en",
  slug: "hello & goodbye",
  title: "Hello </script>",
  translationGroupId: "g",
  publishedAt: Temporal.Instant.from("2026-10-01T10:00:00Z"),
  updatedAt: Temporal.Instant.from("2026-10-02T10:00:00Z"),
  ...patch,
});

const urlFor = (item: PublishedContentEntry): string =>
  `https://site.example/${item.locale}/${encodeURIComponent(item.slug)}`;

describe("sitemapXml", () => {
  it("lists entries with lastmod and escapes the URL", () => {
    const xml = sitemapXml([entry()], { urlFor });

    expect(xml).toContain(
      "<loc>https://site.example/en/hello%20%26%20goodbye</loc>",
    );
    expect(xml).toContain("<lastmod>2026-10-02T10:00:00Z</lastmod>");
    expect(xml).toContain(
      'xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"',
    );
  });

  it("adds hreflang alternates for translations", () => {
    const xml = sitemapXml(
      [entry({ translations: [{ locale: "nl", slug: "hallo" }] })],
      {
        urlFor,
        translationUrlFor: (_e, t) =>
          `https://site.example/${t.locale}/${t.slug}`,
      },
    );

    expect(xml).toContain('hreflang="nl" href="https://site.example/nl/hallo"');
    expect(xml).toContain('hreflang="en"');
  });

  it("refuses relative and non-http URLs and too many entries", () => {
    expect(() => sitemapXml([entry()], { urlFor: () => "/relative" })).toThrow(
      TypeError,
    );
    expect(() =>
      sitemapXml([entry()], {
        urlFor: () => ["java", "script:alert(1)"].join(""),
      }),
    ).toThrow(TypeError);
    expect(() =>
      sitemapXml(
        Array.from({ length: 50_001 }, () => entry()),
        { urlFor },
      ),
    ).toThrow(RangeError);
  });

  it("splits entries and writes an index", () => {
    expect(sitemapChunks([1, 2, 3, 4, 5], 2)).toEqual([[1, 2], [3, 4], [5]]);
    expect(() => sitemapChunks([1], 0)).toThrow(RangeError);
    expect(
      sitemapIndexXml([
        {
          url: "https://site.example/s1.xml",
          lastModified: Temporal.Instant.from("2026-10-01T00:00:00Z"),
        },
      ]),
    ).toContain(
      "<sitemap><loc>https://site.example/s1.xml</loc><lastmod>2026-10-01T00:00:00Z</lastmod></sitemap>",
    );
  });
});

describe("sitemap limits", () => {
  it("refuses a second host and a URL of 2,048 characters", () => {
    expect(() =>
      sitemapXml([entry(), entry({ slug: "b" })], {
        urlFor: (item) =>
          item.slug === "b"
            ? "https://other.example/b"
            : "https://site.example/a",
      }),
    ).toThrow(/one host/);
    expect(() =>
      sitemapXml([entry()], {
        urlFor: () =>
          `https://site.example/${"a".repeat(SITEMAP_MAX_URL_LENGTH)}`,
      }),
    ).toThrow(/shorter than 2048/);
    expect(() =>
      sitemapXml([entry()], { urlFor, origin: "https://elsewhere.example" }),
    ).toThrow(/one host/);
    expect(() =>
      sitemapIndexXml([
        { url: "https://site.example/a.xml" },
        { url: "https://cdn.example/b.xml" },
      ]),
    ).toThrow(/one host/);
  });

  it("adds an x-default alternate next to the translations", () => {
    const xml = sitemapXml(
      [entry({ translations: [{ locale: "nl", slug: "hallo" }] })],
      {
        urlFor,
        translationUrlFor: (_, translation) =>
          `https://site.example/${translation.locale}/${translation.slug}`,
        xDefaultUrlFor: () => "https://site.example/hello",
      },
    );

    expect(xml).toContain(
      '<xhtml:link rel="alternate" hreflang="x-default" href="https://site.example/hello"/>',
    );
    expect(xml).toContain('hreflang="nl"');
  });
});

describe("structured data", () => {
  it("writes Article and BreadcrumbList", () => {
    const article = articleJsonLd(entry({ summary: "S" }), {
      url: "https://site.example/en/x",
      author: "Ada",
      publisher: { name: "Site", logoUrl: "https://site.example/l.png" },
    });

    expect(article).toMatchObject({
      "@type": "Article",
      headline: "Hello </script>",
      description: "S",
      datePublished: "2026-10-01T10:00:00Z",
      author: { name: "Ada" },
    });
    expect(
      breadcrumbJsonLd([
        { name: "Home", url: "https://site.example/" },
        { name: "Blog", url: "https://site.example/blog" },
      ]),
    ).toMatchObject({
      itemListElement: [{ position: 1 }, { position: 2, name: "Blog" }],
    });
  });

  it("escapes the script text so a title cannot close the element", () => {
    const text = jsonLdScript(
      articleJsonLd(entry(), { url: "https://site.example/x" }),
    );

    expect(text).not.toContain("</script>");
    expect(text).not.toContain("<");
    expect(JSON.parse(text).headline).toBe("Hello </script>");
  });

  it("names each node after its page and links the publisher", () => {
    const url = "https://site.example/en/x?ref=1";

    expect(
      articleJsonLd(entry(), {
        url,
        publisher: { name: "Site", id: "https://site.example/#organization" },
      }),
    ).toMatchObject({
      "@id": `${url}#article`,
      publisher: { "@id": "https://site.example/#organization" },
    });
    expect(
      articleJsonLd(entry(), { url, id: "https://site.example/#a" })["@id"],
    ).toBe("https://site.example/#a");
    expect(
      breadcrumbJsonLd([
        { name: "Home", url: "https://site.example/" },
        { name: "X", url },
      ])["@id"],
    ).toBe(`${url}#breadcrumb`);
    expect(breadcrumbJsonLd([])).not.toHaveProperty("@id");
    expect(() => articleJsonLd(entry(), { url, id: "#article" })).toThrow(
      /absolute IRI/,
    );
  });
});
