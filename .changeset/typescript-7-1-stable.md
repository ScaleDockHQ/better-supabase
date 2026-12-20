---
"better-supabase": patch
---

The content mapper and the CLI's symbol tier are tested on the stable TypeScript 7.1.2, so `gen.contentMapper` no longer needs the 7.1 beta. The `typescript` peer still accepts 5.0 and later, and the published types stay checked on TypeScript 6.0 and 7.0. The event catalog lists some properties in a different order; every schema accepts the same events.
