---
"better-supabase": patch
---

The profile guard now refuses, for signed-in and anonymous callers, an `avatar_path` that is a URL, starts with `/` or `\`, or climbs out of its folder with `..`, so an app that turns the path into an image URL can't be pointed at another host. Over an app's own profiles table it also refuses the reserved usernames (`blocks.profiles.options.reservedUsernames`), which only the block's own table checked before.
