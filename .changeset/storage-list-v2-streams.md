---
"better-supabase": minor
---

Breaking: a bucket's `list` and `sweep` refuse the bucket root unless you pass `root: true`, and return objects in byte order of the full path. They now page with Storage's list v2 cursor, which answers in about 1 ms at any depth where list v1 took 87 s at offset 49,000 under row level security, and fall back to list v1 on servers without it. On a server runtime `upload` sends a Blob as a stream instead of multipart form data, a stream or an untyped Blob is stored as `application/octet-stream`, and the new `downloadStream` returns the object as a stream. `reserveResumable` takes a `contentType`, checks it and always sends it as TUS metadata, and `claimReserved` checks the stored type and size against the bucket and removes a refused object. `signedUrls` signs at most 1,000 paths per request, and a `423` status from Storage maps to a retryable `network` error.
