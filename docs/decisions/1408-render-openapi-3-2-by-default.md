# 1408: Render OpenAPI 3.2 by default

- Status: accepted
- Date: 2026-12-15
- Summary: OpenAPI documents are 3.2 when no version is given; `version: "3.1"` keeps the old output

## Context

The default was 3.1 from when tools did not read 3.2 yet. 3.2 has been final
since September 2025. Four of the five reference UIs the library pins read it
(Scalar, Swagger UI, Redoc and RapiDoc); Stoplight Elements lists 3.1 as its
newest. In 3.1 the document URL, named servers, streamed item schemas and nested
tags travel as `x-` extensions, which most tools ignore.

## Decision

`SPEC_PINS.openapi` is the 3.2 pin, and it is the default of `api.openapi()`,
`createOpenApi()`, `openapiFormat` and `spec emit`. A finished document that an
entry exports keeps the version it declares when the config names none, because
`spec emit` can't change it.

`SPEC_PINS.securityProfiles` stays on the pinned proposal text. Its successor is
an open pull request, and the preview must not follow text that can still
change.

## Alternatives considered

- Wait until every UI reads 3.2. One optional UI would hold back the default,
  and a document for it takes one option.

## Consequences

A committed `openapi.json` without a version in its config changes on the next
`spec emit`. 3.1 stays supported and tested against its schema.
