import { isPlainObject } from "../core/clone.ts";
import { specResponse } from "./serialize.ts";

/** Where RFC 9727 puts a publisher's catalog. */
export const API_CATALOG_PATH = "/.well-known/api-catalog";

/** The media type of a catalog: Linkset JSON with the RFC 9727 profile. */
export const API_CATALOG_CONTENT_TYPE =
  'application/linkset+json; profile="https://www.rfc-editor.org/info/rfc9727"';

/** One target of a link relation (RFC 9264). */
export interface LinksetTarget {
  readonly href: string;
  readonly type?: string;
  readonly title?: string;
}

/** The links of one resource, the `anchor`. */
export interface LinksetContext {
  readonly anchor: string;
  /** Each API of the catalog. */
  readonly item?: readonly LinksetTarget[];
  /** The machine-readable description, the OpenAPI document. */
  readonly "service-desc"?: readonly LinksetTarget[];
  /** The documentation for people. */
  readonly "service-doc"?: readonly LinksetTarget[];
  readonly "terms-of-service"?: readonly LinksetTarget[];
}

/** An API catalog (RFC 9727) as a linkset document (RFC 9264). */
export interface ApiCatalog {
  readonly linkset: readonly LinksetContext[];
}

export interface ApiCatalogEntry {
  /** The OpenAPI document: from `createOpenApi`, or the one `gen api` writes. */
  readonly document: object;
  /** Where the document is served, absolute or relative to the origin. */
  readonly documentUrl: string;
  /** The API's endpoint. Default the document's first server. */
  readonly url?: string;
  /** Its documentation. Default the document's `externalDocs.url`. */
  readonly docsUrl?: string;
}

export interface ApiCatalogOptions {
  /** The public origin of the site, such as `https://example.com`. */
  readonly origin: string;
  readonly apis: readonly ApiCatalogEntry[];
}

/** The string at `path` in a document, when there is one. */
function text(document: unknown, ...path: readonly string[]) {
  let value = document;

  for (const key of path) {
    value = isPlainObject(value) ? value[key] : undefined;
  }

  return typeof value === "string" && value !== "" ? value : undefined;
}

/**
 * The URL of the first server. OpenAPI resolves it against the document, and
 * reads a document without servers as `/`. A template with variables names no
 * one endpoint, so it falls back to the same root.
 */
function serverUrl(document: object, documentUrl: string): string {
  const servers = isPlainObject(document) ? document["servers"] : undefined;
  const first: unknown = Array.isArray(servers) ? servers[0] : undefined;
  const url = text(first, "url") ?? "/";

  return new URL(url.includes("{") ? "/" : url, documentUrl).href;
}

/**
 * The catalog of a site's APIs for `/.well-known/api-catalog` (RFC 9727): one
 * `item` per API, and for each API its OpenAPI document as `service-desc`, its
 * documentation as `service-doc` and its `info.termsOfService`. The endpoint,
 * title and links come from the document. Only list APIs the public may know
 * about.
 */
export function apiCatalog(options: ApiCatalogOptions): ApiCatalog {
  const apis = options.apis.map((api) => {
    const documentUrl = new URL(api.documentUrl, options.origin).href;

    const resolve = (url: string | undefined): string | undefined =>
      url === undefined ? undefined : new URL(url, documentUrl).href;

    return {
      title: text(api.document, "info", "title"),
      documentUrl,
      url: resolve(api.url) ?? serverUrl(api.document, documentUrl),
      docs: resolve(api.docsUrl ?? text(api.document, "externalDocs", "url")),
      terms: resolve(text(api.document, "info", "termsOfService")),
    };
  });

  return {
    linkset: [
      {
        anchor: new URL(API_CATALOG_PATH, options.origin).href,
        item: apis.map(({ url, title }) => ({
          href: url,
          ...(title === undefined ? {} : { title }),
        })),
      },
      ...apis.map(({ url, documentUrl, docs, terms }): LinksetContext => ({
        anchor: url,
        "service-desc": [{ href: documentUrl, type: "application/json" }],
        ...(docs === undefined ? {} : { "service-doc": [{ href: docs }] }),
        ...(terms === undefined
          ? {}
          : { "terms-of-service": [{ href: terms }] }),
      })),
    ],
  };
}

/**
 * Serves a catalog at `/.well-known/api-catalog`: Linkset JSON with the RFC
 * 9727 profile, the `api-catalog` link on `GET` and `HEAD`, and the ETag and
 * 304 of `specResponse`.
 */
export async function apiCatalogResponse(
  catalog: ApiCatalog,
  request?: Request,
): Promise<Response> {
  const response = await specResponse(catalog, request, {
    contentType: API_CATALOG_CONTENT_TYPE,
  });

  if (response.ok || response.status === 304) {
    response.headers.set("link", `<${API_CATALOG_PATH}>; rel="api-catalog"`);
  }

  return response;
}
