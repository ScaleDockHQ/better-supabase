---
"better-supabase": patch
---

`permissionCatalog()` now sorts keys by code point, the order the access token hook uses (`collate "C"`). With a permission key that holds a character outside the Basic Multilingual Plane, such as an emoji, the app computed another catalog hash than the database, so it never read the bitset claim and asked the database on every check.
