---
"better-supabase": minor
---

`resumeUIStreamResponse` from `better-supabase/ai-sdk/workflow` takes three new options. `messageMetadata` is called with each chunk, as in the AI SDK's `toUIMessageStream`, and its value goes on the `start` and `finish` chunks, or after another chunk as a `message-metadata` chunk; the function takes the app's `UIMessage` type, so the metadata is typed. `onError` maps the text of the run's `error` chunks and turns a failed read of the World's stream into a closing `error` chunk. `keepAliveMs` sends SSE keep-alive comments through `createUIMessageStreamResponse`. The response now returns as soon as the stream's tail is known instead of waiting for the run's next chunk, and a client that resumes after the run's last chunk gets a closing `finish` chunk. A read that fails after the response opened now aborts the body instead of answering `missingStatus`; a run that doesn't exist still answers `missingStatus`.
