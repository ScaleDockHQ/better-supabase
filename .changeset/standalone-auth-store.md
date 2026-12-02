---
"better-supabase": minor
---

`createAuthStore(supabase.auth)` from `better-supabase/next/client` (and `better-supabase/client`) gives an app with its own supabase-js client the auth store `useAuthRouter` and `watchAuthIdentity` take, without `bindClient` or a schema: it follows the session, keeps the snapshot through a token refresh, and reads the stored session again when the tab becomes visible. `bindClient` now builds its `auth` with it. A `signed_out` event from it carries `endedAccessToken`, the last access token of the session that ended, so the app can ask the server why it ended.
