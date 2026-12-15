---
"better-supabase": minor
---

**Breaking:** OpenAPI documents render as 3.2 when no version is given, in `api.openapi()`, `createOpenApi()`, the Data API document of the Create page and `better-supabase spec emit`. To keep the old output, pass `version: "3.1"` (or set it on the output in `api.specs`). A finished document that an entry exports keeps the version it declares. `SPEC_PINS.openapi` is now the 3.2 release, and `3.3-preview` follows a newer commit of the OpenAPI draft.
