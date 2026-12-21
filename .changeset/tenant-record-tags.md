---
"better-supabase": minor
---

`tagFor(table, id, { tenant })` and `defineTags(tables).<table>.record(id, tenant)` now include the tenant (`bsb:<table>@<tenant>:<id>`) instead of dropping it, while one-argument `.record(id)` keeps `bsb:<table>:<id>`. `cacheTagsOf` invalidates both the global row tag and the tenant-scoped row tag (`bsb:<table>@*:<id>` for writes without a tenant), and tenant-scoped reads through `bsb.tag`, `bsb.tags`, `bsb.cached` and `bsb.public` tag entries with `bsb:<table>@<tenant>:<id>` and `bsb:<table>@*:<id>` so a write to the same row id in another tenant leaves them cached.
