/** A JSON-LD object (schema.org vocabulary). */
export type JsonLd = Readonly<Record<string, unknown>>;

/** The `@context` of every node. */
export const SCHEMA_ORG = "https://schema.org";

/**
 * The `@id` of a node: `id` when given, or the page's URL with `#fragment`, so
 * the same page always names the same node. Without an absolute `url` there is
 * nothing stable to name, and the node gets no `@id`. A relative `id` throws.
 */
export function nodeId(
  id: string | undefined,
  url: string | undefined,
  fragment: string,
): JsonLd {
  if (id !== undefined) {
    if (!URL.canParse(id)) {
      throw new TypeError(`A JSON-LD @id is an absolute IRI, not "${id}"`);
    }

    return { "@id": id };
  }

  if (url === undefined || !URL.canParse(url)) {
    return {};
  }

  const page = new URL(url);

  page.hash = fragment;

  return { "@id": page.href };
}

/**
 * The nodes of one page as a single document: the schema.org `@context` moves
 * to the top and the nodes go in `@graph`, where they refer to each other by
 * `@id`. A node with another `@context` keeps its own.
 */
export function jsonLdGraph(nodes: readonly JsonLd[]): JsonLd {
  return {
    "@context": SCHEMA_ORG,
    "@graph": nodes.map((node) => {
      const { "@context": context, ...rest } = node;

      return context === undefined || context === SCHEMA_ORG ? rest : node;
    }),
  };
}

const isNodeList = (
  data: JsonLd | readonly JsonLd[],
): data is readonly JsonLd[] => Array.isArray(data);

/**
 * The JSON text for a `<script type="application/ld+json">` element. A list of
 * nodes is written as one `@graph` (`jsonLdGraph`). `<`, `>` and `&` and the
 * line separators are escaped as `\uXXXX`, so a title with `</script>` cannot
 * close the element.
 */
export function jsonLdScript(data: JsonLd | readonly JsonLd[]): string {
  return JSON.stringify(isNodeList(data) ? jsonLdGraph(data) : data)
    .replaceAll("<", String.raw`\u003c`)
    .replaceAll(">", String.raw`\u003e`)
    .replaceAll("&", String.raw`\u0026`)
    .replaceAll("\u2028", String.raw`\u2028`)
    .replaceAll("\u2029", String.raw`\u2029`);
}
