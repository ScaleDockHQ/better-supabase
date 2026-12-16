import type { PublishedContentEntry } from "./content.ts";
import type { JsonLd } from "./json-ld.ts";

import { SCHEMA_ORG_TRAINED_ALGORITHMIC_MEDIA } from "../ai-origin.ts";
import { nodeId, SCHEMA_ORG } from "./json-ld.ts";

/** The most URLs a sitemap file may list (sitemaps.org protocol 0.9). */
export const SITEMAP_MAX_URLS = 50_000;

/** The most bytes an uncompressed sitemap file may hold: 50 MiB. */
export const SITEMAP_MAX_BYTES = 52_428_800;

/** A sitemap URL is shorter than this many characters. */
export const SITEMAP_MAX_URL_LENGTH = 2048;

export interface SitemapOptions {
  /** The absolute URL of an entry's page in its own locale. */
  readonly urlFor: (entry: PublishedContentEntry) => string;
  /**
   * The absolute URL of a translation's page, for `hreflang` alternates. Left
   * out, the sitemap carries no alternates.
   */
  readonly translationUrlFor?: (
    entry: PublishedContentEntry,
    translation: { readonly locale: string; readonly slug: string },
  ) => string;
  /**
   * The page for a reader whose language none of the translations matches,
   * listed as the `x-default` alternate. Needs `translationUrlFor`.
   */
  readonly xDefaultUrlFor?: (entry: PublishedContentEntry) => string;
  /**
   * The origin every `loc` must have, such as `https://example.com`: a sitemap
   * lists the URLs of the host it is served from. Default the first entry's.
   */
  readonly origin?: string;
  /** The `changefreq` hint. Search engines mostly ignore it; default none. */
  readonly changeFrequency?:
    | "always"
    | "hourly"
    | "daily"
    | "weekly"
    | "monthly"
    | "yearly"
    | "never";
}

const XML_ENTITIES: Readonly<Record<string, string>> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&apos;",
};

function xml(text: string): string {
  return text.replaceAll(/[&<>"']/g, (char) => XML_ENTITIES[char] ?? char);
}

/** An absolute http or https URL, or a `TypeError`. */
export function absolute(url: string): string {
  const parsed = new URL(url);

  if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
    throw new TypeError(`A sitemap URL must be http or https: ${url}`);
  }

  return parsed.toString();
}

/** An absolute URL under 2,048 characters on the sitemap's one origin. */
function locOf(url: string, origin: { value?: string }): string {
  const loc = absolute(url);

  if (loc.length >= SITEMAP_MAX_URL_LENGTH) {
    throw new RangeError(
      `A sitemap URL is shorter than ${SITEMAP_MAX_URL_LENGTH} characters: ${loc.slice(0, 80)}...`,
    );
  }

  const own = new URL(loc).origin;

  origin.value ??= own;

  if (own !== origin.value) {
    throw new RangeError(
      `A sitemap lists URLs of one host (${origin.value}), not ${own}`,
    );
  }

  return loc;
}

/** The document, refusing one above `SITEMAP_MAX_BYTES`. */
function sized(document: string): string {
  if (new TextEncoder().encode(document).byteLength > SITEMAP_MAX_BYTES) {
    throw new RangeError(
      `A sitemap file holds at most ${SITEMAP_MAX_BYTES} bytes; split the entries with sitemapChunks`,
    );
  }

  return document;
}

/**
 * A sitemap (sitemaps.org 0.9) of published entries, with `lastmod` from the
 * entry's update time and `hreflang` alternates from its translations, plus
 * `x-default` with `xDefaultUrlFor`. More than 50,000 entries or 50 MiB throws:
 * split them with `sitemapChunks` and list the files in `sitemapIndexXml`. URLs
 * are escaped, absolute, shorter than 2,048 characters, and every `loc` is on
 * one origin. Alternates may point at other hosts.
 */
export function sitemapXml(
  entries: readonly PublishedContentEntry[],
  options: SitemapOptions,
): string {
  if (entries.length > SITEMAP_MAX_URLS) {
    throw new RangeError(
      `A sitemap lists at most ${SITEMAP_MAX_URLS} URLs; split the entries with sitemapChunks`,
    );
  }

  const origin: { value?: string } =
    options.origin === undefined
      ? {}
      : { value: new URL(options.origin).origin };

  const link = (hreflang: string, url: string): string => {
    const href = absolute(url);

    if (href.length >= SITEMAP_MAX_URL_LENGTH) {
      throw new RangeError(
        `A sitemap URL is shorter than ${SITEMAP_MAX_URL_LENGTH} characters`,
      );
    }

    return `<xhtml:link rel="alternate" hreflang="${xml(hreflang)}" href="${xml(href)}"/>`;
  };

  const urls = entries.map((entry) => {
    const translated = (entry.translations ?? []).flatMap((translation) =>
      options.translationUrlFor === undefined
        ? []
        : [
            link(
              translation.locale,
              options.translationUrlFor(entry, translation),
            ),
          ],
    );

    const alternates =
      translated.length === 0 || options.xDefaultUrlFor === undefined
        ? translated
        : [...translated, link("x-default", options.xDefaultUrlFor(entry))];

    const own =
      alternates.length === 0
        ? []
        : [link(entry.locale, options.urlFor(entry))];

    return [
      "<url>",
      `<loc>${xml(locOf(options.urlFor(entry), origin))}</loc>`,
      `<lastmod>${entry.updatedAt.toString()}</lastmod>`,
      ...(options.changeFrequency === undefined
        ? []
        : [`<changefreq>${options.changeFrequency}</changefreq>`]),
      ...own,
      ...alternates,
      "</url>",
    ].join("");
  });

  return sized(
    `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">${urls.join("")}</urlset>\n`,
  );
}

/** Splits entries into groups a single sitemap file can hold. */
export function sitemapChunks<T>(
  entries: readonly T[],
  size: number = SITEMAP_MAX_URLS,
): T[][] {
  if (!Number.isInteger(size) || size < 1 || size > SITEMAP_MAX_URLS) {
    throw new RangeError(`A chunk holds 1 to ${SITEMAP_MAX_URLS} entries`);
  }

  const chunks: T[][] = [];

  for (let index = 0; index < entries.length; index += size) {
    chunks.push(entries.slice(index, index + size));
  }

  return chunks;
}

/**
 * A sitemap index that lists sitemap files by absolute URL, all on one origin,
 * at most 50,000 files and 50 MiB.
 */
export function sitemapIndexXml(
  files: readonly {
    readonly url: string;
    readonly lastModified?: Temporal.Instant;
  }[],
): string {
  if (files.length > SITEMAP_MAX_URLS) {
    throw new RangeError(
      `A sitemap index lists at most ${SITEMAP_MAX_URLS} sitemaps`,
    );
  }

  const origin: { value?: string } = {};

  const items = files.map(
    (file) =>
      `<sitemap><loc>${xml(locOf(file.url, origin))}</loc>${file.lastModified === undefined ? "" : `<lastmod>${file.lastModified.toString()}</lastmod>`}</sitemap>`,
  );

  return sized(
    `<?xml version="1.0" encoding="UTF-8"?>\n<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${items.join("")}</sitemapindex>\n`,
  );
}

export interface ArticleJsonLdOptions {
  readonly url: string;
  /** The node's `@id`. Default `url` with `#article`. */
  readonly id?: string;
  /** The author's name, or a person or organization object. */
  readonly author?: string;
  readonly publisher?: {
    readonly name: string;
    readonly logoUrl?: string;
    /** The `@id` of the site's `Organization` node in the same graph. */
    readonly id?: string;
  };
  readonly imageUrl?: string;
  /** `Article`, `BlogPosting` or `NewsArticle`. Default `Article`. */
  readonly type?: "Article" | "BlogPosting" | "NewsArticle";
}

/**
 * Schema.org `Article` structured data for a published entry. An entry with an
 * `aiOrigin` gets the `digitalSourceType` of text a trained model made.
 */
export function articleJsonLd(
  entry: PublishedContentEntry,
  options: ArticleJsonLdOptions,
): JsonLd {
  return {
    "@context": SCHEMA_ORG,
    "@type": options.type ?? "Article",
    ...nodeId(options.id, options.url, "article"),
    headline: entry.title,
    ...(entry.summary === undefined ? {} : { description: entry.summary }),
    inLanguage: entry.locale,
    ...(entry.aiOrigin === undefined
      ? {}
      : { digitalSourceType: SCHEMA_ORG_TRAINED_ALGORITHMIC_MEDIA }),
    mainEntityOfPage: { "@type": "WebPage", "@id": absolute(options.url) },
    datePublished: entry.publishedAt.toString(),
    dateModified: entry.updatedAt.toString(),
    ...(options.imageUrl === undefined
      ? {}
      : { image: absolute(options.imageUrl) }),
    ...(options.author === undefined
      ? {}
      : { author: { "@type": "Person", name: options.author } }),
    ...(options.publisher === undefined
      ? {}
      : {
          publisher: {
            "@type": "Organization",
            ...nodeId(options.publisher.id, undefined, "organization"),
            name: options.publisher.name,
            ...(options.publisher.logoUrl === undefined
              ? {}
              : {
                  logo: {
                    "@type": "ImageObject",
                    url: absolute(options.publisher.logoUrl),
                  },
                }),
          },
        }),
  };
}

export interface BreadcrumbJsonLdOptions {
  /** The node's `@id`. Default the last item's URL with `#breadcrumb`. */
  readonly id?: string;
}

/**
 * Schema.org `BreadcrumbList`, positions counted from 1. The last item is the
 * page itself.
 */
export function breadcrumbJsonLd(
  trail: readonly { readonly name: string; readonly url: string }[],
  options: BreadcrumbJsonLdOptions = {},
): JsonLd {
  return {
    "@context": SCHEMA_ORG,
    "@type": "BreadcrumbList",
    ...nodeId(options.id, trail.at(-1)?.url, "breadcrumb"),
    itemListElement: trail.map((item, index) => ({
      "@type": "ListItem",
      position: index + 1,
      name: item.name,
      item: absolute(item.url),
    })),
  };
}
