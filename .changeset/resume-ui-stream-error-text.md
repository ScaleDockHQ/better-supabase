---
"better-supabase": minor
---

Error text is masked unless you pass `onError`. `resumeUIStreamResponse` and the `durableChat` responses now send "An error occurred.", the AI SDK's default, for every error a run wrote: a run's error, a tool's error and an invalid tool call. With `@ai-sdk/workflow` 2.0.122 and earlier, a client used to get the raw error message. Pass `onError` to `resumeUIStreamResponse` to choose the text: it is called once per error with the error the run wrote, and its return value now reaches the client with every `@ai-sdk/workflow` release. With 2.0.123 and later, the transform used to replace that text with its own default, and tool errors skipped `onError` with every release.

The `x-workflow-stream-tail-index` header no longer counts the `finish-step` and `finish` chunks that close a stream before the run has ended them. A client that resumes from the header's index plus one, or with a negative `startIndex`, while the run is still writing now gets exactly the chunks it lacks, where it used to skip two.
