import { describe, expect, it } from "vitest";

import { apiCatalog, apiCatalogResponse } from "../../src/spec/api-catalog.ts";

const origin = "https://example.com";

describe("apiCatalog", () => {
  it("lists each API with the links its document holds", () => {
    const catalog = apiCatalog({
      origin,
      apis: [
        {
          document: {
            openapi: "3.1.2",
            info: { title: "Block API", termsOfService: "/terms" },
            externalDocs: { url: "https://docs.example.com/api" },
            servers: [{ url: "/v1" }],
          },
          documentUrl: "/api/openapi.json",
        },
        { document: {}, documentUrl: "/other.json", docsUrl: "/docs/other" },
      ],
    });

    expect(catalog).toEqual({
      linkset: [
        {
          anchor: "https://example.com/.well-known/api-catalog",
          item: [
            { href: "https://example.com/v1", title: "Block API" },
            { href: "https://example.com/" },
          ],
        },
        {
          anchor: "https://example.com/v1",
          "service-desc": [
            {
              href: "https://example.com/api/openapi.json",
              type: "application/json",
            },
          ],
          "service-doc": [{ href: "https://docs.example.com/api" }],
          "terms-of-service": [{ href: "https://example.com/terms" }],
        },
        {
          anchor: "https://example.com/",
          "service-desc": [
            {
              href: "https://example.com/other.json",
              type: "application/json",
            },
          ],
          "service-doc": [{ href: "https://example.com/docs/other" }],
        },
      ],
    });
  });

  it("takes the endpoint it is given over the document's servers", () => {
    const { linkset } = apiCatalog({
      origin,
      apis: [
        {
          document: { servers: [{ url: "https://{region}.example.com" }] },
          documentUrl: "/a.json",
        },
        {
          document: { servers: [{ url: "/v1" }] },
          documentUrl: "/b.json",
          url: "/api/b",
        },
      ],
    });

    expect(linkset[0]?.item?.map(({ href }) => href)).toEqual([
      "https://example.com/",
      "https://example.com/api/b",
    ]);
  });
});

describe("apiCatalogResponse", () => {
  const catalog = apiCatalog({ origin, apis: [] });
  const url = `${origin}/.well-known/api-catalog`;

  it("serves Linkset JSON and the api-catalog link", async () => {
    const response = await apiCatalogResponse(catalog, new Request(url));

    expect(response.headers.get("content-type")).toBe(
      'application/linkset+json; profile="https://www.rfc-editor.org/info/rfc9727"',
    );
    expect(response.headers.get("link")).toBe(
      '</.well-known/api-catalog>; rel="api-catalog"',
    );
    await expect(response.json()).resolves.toEqual(catalog);
  });

  it("answers HEAD with the link and refuses POST", async () => {
    const head = await apiCatalogResponse(
      catalog,
      new Request(url, { method: "HEAD" }),
    );

    const post = await apiCatalogResponse(
      catalog,
      new Request(url, { method: "POST" }),
    );

    expect(head.headers.get("link")).toContain("api-catalog");
    await expect(head.text()).resolves.toBe("");
    expect(post.status).toBe(405);
    expect(post.headers.get("link")).toBeNull();
  });
});
