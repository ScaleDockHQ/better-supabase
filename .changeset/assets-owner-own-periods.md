---
"better-supabase": minor
---

With `ownerAccess`, an asset's owner now reads only the ownership periods in which it was the owner, so a customer no longer sees former owners' names and notes. Set `ownerAccess.history: "all"` to keep the whole history visible to owners. The assets block also takes `options.links` to reuse an app's own asset column on work items, booking resources and order, invoice and quote lines, or to leave a target out, and the meter reading, due check, vehicle, identifier and depreciation tables can be mapped to `null` when an app doesn't use them.

Run `better-supabase upgrade` for `assets` to move to module version 4. An app that relies on owners reading the whole history sets `history: "all"` before it upgrades.
