---
"better-supabase": minor
---

Structured data uses one `@graph` per page, published content gets Markdown twins, and your APIs get a catalog.

- Each JSON-LD builder gives its node an `@id`: the page's URL with a fragment such as `#article`, `#product`, `#event` or `#job`, or the `id` you pass. `publisher.id` on `articleJsonLd` refers to the site's `Organization` node. `jsonLdGraph(nodes)` returns the nodes of a page as one `@graph`.
- `markdownResponse`, `prefersMarkdown` and `markdownAlternateHeaders` from `better-supabase/blocks/content` serve a page as `text/markdown` at its `.md` URL and to clients that ask for it, with `Vary: Accept`.
- `apiCatalog` and `apiCatalogResponse` from `better-supabase/spec` serve `/.well-known/api-catalog` (RFC 9727) from your OpenAPI documents.

**Breaking.** `jsonLdScript` with a list wrote a JSON array. It now writes one object:

| Before                                           | After                                                                           |
| ------------------------------------------------ | ------------------------------------------------------------------------------- |
| `[{ "@context": ..., "@type": "Article" }, ...]` | `{ "@context": "https://schema.org", "@graph": [{ "@type": "Article" }, ...] }` |

Search engines read both forms. Code that parses the script's text reads `@graph`.
