---
"better-supabase": patch
---

The projects block's `save_initiative`, `archive_initiative` and `remove_initiative` failed on every call with "missing FROM-clause entry for table initiatives", because they passed the `initiatives.manage` permission key to the permission check unquoted. They now check the key as text.
