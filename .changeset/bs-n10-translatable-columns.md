---
"better-supabase": minor
---

An `appTables` column can now be translatable (ADR 1381). Set `type: "jsonb"` and `translatable: true`, with an optional `locales` list, and the column stores one text per locale such as `{ "en": "Chair", "nl-BE": "Stoel" }`. A check keeps the shape, `public.bsb_translate` reads a locale with a fallback chain (`nl-BE`, then `nl`, then your default), the table's `_view` gets `<column>_localized` for the caller's locale (from the `Accept-Language` header or the `bsb.locale` setting), and `search` covers every locale. `better-supabase` exports `translate`, `localeChain`, `exportTranslations` and `importTranslations` for the same chain in TypeScript and for one import and export column per locale.
