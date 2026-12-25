---
"better-supabase": patch
---

A block's extra `fields` take a number for an `int8` or `numeric` column, next to text, and return it as text. The check refused every number, including the ones the block's own functions return, so a row with such a column could be neither saved nor read. A number past 2^53 is still a `validation` error. This applies to every block that takes `fields` checked by the generated columns (`columnsSchema`).
