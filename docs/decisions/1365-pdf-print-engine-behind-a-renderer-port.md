# 1365: The PDF print engine renders behind a port and records what it printed

- Status: accepted
- Date: 2026-12-11
- Summary: The PDF print engine renders behind a port, prints a document again from its issued letterhead and records every PDF

## Context

`document-templates` renders a document's variables and text and freezes an
issued invoice, but no block makes the PDF, so every app wires its own
letterhead, logo, footer and paper size, and an edit of the letterhead
silently changes how an old invoice prints. A multi-entity business needs a
letterhead and a format per legal entity, document type and locale. A PDF
renderer is heavy (a headless browser, React PDF) and the core entries may
not depend on one (invariants 1 and 6).

## Decision

- The `print-formats` block adds `letterheads` (per legal entity or
  organization, with a version), `print_formats` (per document type, entity,
  locale and name, with paper, orientation, margins in millimetres and CSS)
  and `printed_documents` (append-only).
- `resolve_print_format` picks the entity's format before the
  organization's and an exact locale before any locale. The letterhead is the
  format's, else the entity's `default`, else the organization's.
- `record_printed_document` resolves the format and letterhead again and
  stores copies of them with the SHA-256 of the HTML and of the PDF, the
  storage path (never a URL) and the renderer's name. A guard trigger refuses
  updates and deletes.
- The TypeScript side has a pure `composeHtml` (escaping, `@page` rule), a
  `PdfRenderer` port and `createPrinter`. Three adapters are typed
  structurally over what they call, with no import: `browserRenderer`
  (Puppeteer or Playwright shaped), `reactPdfRenderer` and `httpRenderer`
  (a PDF service over `fetch`). Hashing uses Web Crypto.
- A document that was printed before prints again from the format and
  letterhead of its first PDF, unless the caller passes `issued: false`.
  Nothing new is recorded then, and `unchanged` reports whether the HTML hash
  still matches.

## Alternatives considered

- Depending on Puppeteer or React PDF as an optional peer. The structural
  types do the same without a peer entry, a version pin or a bundle entry.
- Reading the letterhead at render time without a copy. An edit then
  changes every old PDF that is printed again, which is the problem.
- Extending `document-templates` with letterheads. Templates hold the body
  and text, formats hold the page; the split lets an app print without
  templates and keeps each block's tables small.

## Consequences

An app brings its renderer and its storage and writes one callback for each.
Equal HTML hashes are guaranteed by the engine, equal PDF bytes only by a
renderer that is deterministic. Moving a document between legal entities
does not move its earlier PDFs.

The Next.js example lists the print engine as planned in its block coverage until
its letterhead editor and Print PDF button exist.
