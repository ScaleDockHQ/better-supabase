---
"better-supabase": patch
---

The ai-chat block renders again when an app maps a participant kind's column (`team_id`, `customer_user_id`, `email` or `contact_id`) to null: that kind then gets no unique key and its check never passes.
