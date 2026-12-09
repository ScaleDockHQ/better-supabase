---
"better-supabase": minor
---

The imports block can store the mapping a user confirmed per organization and source. Turn it on with `imports.options.mappingProfiles: true`: `imports.mappings.get`, `upsert` and `delete` read and write it for members with `imports.manage`, with a version that rejects a stale save as `IMPORT_MAPPING_CHANGED`, and each change records an `import_mapping.*` event and an audit entry.
