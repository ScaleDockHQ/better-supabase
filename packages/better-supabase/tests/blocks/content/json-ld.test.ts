import { describe, expect, it } from "vitest";

import {
  jsonLdGraph,
  jsonLdScript,
  nodeId,
} from "../../../src/blocks/content/json-ld.ts";

describe("nodeId", () => {
  it("names a node after its page unless an id is given", () => {
    expect(nodeId(undefined, "https://site.example/x#top", "article")).toEqual({
      "@id": "https://site.example/x#article",
    });
    expect(nodeId("urn:node:1", "https://site.example/x", "article")).toEqual({
      "@id": "urn:node:1",
    });
    expect(nodeId(undefined, undefined, "article")).toEqual({});
    expect(nodeId(undefined, "/relative", "article")).toEqual({});
    expect(() => nodeId("#article", undefined, "article")).toThrow(
      /absolute IRI/,
    );
  });
});

describe("jsonLdGraph", () => {
  const nodes = [
    { "@context": "https://schema.org", "@type": "Article", name: "</script>" },
    { "@context": "https://other.example", "@type": "Thing" },
    { "@type": "Organization", "@id": "https://site.example/#organization" },
  ];

  const graph = {
    "@context": "https://schema.org",
    "@graph": [
      { "@type": "Article", name: "</script>" },
      { "@context": "https://other.example", "@type": "Thing" },
      { "@type": "Organization", "@id": "https://site.example/#organization" },
    ],
  };

  it("moves the schema.org context to the top and keeps another one", () => {
    expect(jsonLdGraph(nodes)).toEqual(graph);
  });

  it("is what jsonLdScript writes for a list", () => {
    const text = jsonLdScript(nodes);

    expect(text).not.toContain("<");
    expect(JSON.parse(text)).toEqual(graph);
  });
});
