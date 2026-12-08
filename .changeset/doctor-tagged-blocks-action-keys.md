---
"better-supabase": patch
---

Doctor no longer stops with an internal error in BS330 when `@bsb` mapping tags map a block table or column that `tables` or `columns` do not repeat: it primes the module SQL from the tagged blocks. A rule that fails inside now reports BS250 with the rule's code and the error, and the other rules still run. BS427 no longer reports a `blocks.<name>.permissions` key only because it equals the provider's `actionKeys` entry, since some block actions read their key from the config only and removing the entry would change the key their SQL checks. It still reports a block key when a render without it gives the same files. Generated SQL does not change.
