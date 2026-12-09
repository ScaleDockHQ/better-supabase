---
"better-supabase": patch
---

Record types a block registers take the provider's action keys, doctor reports a block render it cannot do instead of passing over it, and providers can declare tenant id-set helpers for BS213.

- The record types a block registers, such as `calendar_event`, `person`, `ledger_account` and `message`, resolve each permission key as the block's own SQL does: `blocks.<name>.permissions`, then the provider's `actionKeys.blocks`, then the block's default. The custom fields, subjects, relations, approvals and pipelines checks that go through the registry now check the provider's key instead of the default.
- BS427 resolves those record types again when it probes a block `permissions` entry, so an entry equal to the provider's key is reported and one that changes a record type's key is not. When doctor cannot render the blocks for the probe, it says so.
- BS346 renders a block with the layout `gen` uses, mapping tags and the app's own tables included, so a calendar over a tagged rules table no longer reports its share-links types as unknown. A render that fails is reported with its error.
- BS324 and BS336 report a render that fails instead of returning no findings.
- An authorization provider can list its tenant id-set helpers, which return every tenant where the caller holds a key, in the new `tenantIdSets` field. BS213 reads them as tenant pins, as it reads `permissionFilters`. BS430 and BS428 ignore them, so a shared function that calls one is still refused. `permissionFilters` works as before.
