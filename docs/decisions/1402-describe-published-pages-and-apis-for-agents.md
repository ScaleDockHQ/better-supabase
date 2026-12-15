# 1402: Describe published pages and APIs for agents

- Status: accepted
- Date: 2026-12-15

## Context

The content block wrote sitemaps, robots.txt, `llms.txt` and JSON-LD, but each
JSON-LD node stood alone, without an `@id` another node could refer to. Nothing
served a page as Markdown or listed a site's APIs where RFC 9727 says clients
look.

## Decision

- Each JSON-LD builder sets `@id` to the page's absolute URL with a fixed
  fragment, or to the `id` it is given. `jsonLdGraph` moves the schema.org
  context to the top, and `jsonLdScript` uses it for a list.
- `src/blocks/content/markdown.ts` answers with the app's Markdown. It
  negotiates on `Accept` and compares the path of the request with the twin's to
  decide whether the answer was negotiated. The app writes the Markdown, because
  an entry's body is whatever JSON its editor stores.
- `apiCatalog` in `src/spec/api-catalog.ts` builds the linkset from the OpenAPI
  documents, and `apiCatalogResponse` serves it through `specResponse`.

## Alternatives considered

- A catalog route written by `gen api`. A site has one catalog for all its APIs,
  and the generator knows only its own document and not the public origin.
- A JSON to Markdown converter for editor documents. Each editor has its own
  format and its own serializer.
- `406` for an `Accept` that takes neither form. RFC 9110 allows the default
  representation, and a page that fails helps nobody.

## Consequences

`jsonLdScript` with a list writes an object instead of an array. An `@id`
changes when a page's URL changes, so pass `id` for a node that must keep its
name.
