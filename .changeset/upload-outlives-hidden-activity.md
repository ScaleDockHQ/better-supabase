---
"better-supabase": patch
---

`useUpload` no longer aborts an upload when Next.js hides its route in an `<Activity>`. Before, the upload stopped and the hook stayed on `uploading` after the route was shown again. The upload now keeps running while hidden, `onSuccess` or `onError` still runs, and the status, progress and result are current when the route returns. Unmounting still aborts it.
