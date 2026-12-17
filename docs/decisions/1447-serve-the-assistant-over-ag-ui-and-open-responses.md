# 1447: Serve the assistant over AG-UI and Open Responses

- Status: accepted
- Date: 2026-12-16
- Summary: Both endpoints start the chat assistant, so a protocol never gets its own run store, checks or history

## Context

The assistant answered only over the AI SDK's UI message stream. Front ends that
speak AG-UI and servers with an OpenAI-style client each needed their own route,
and each such route would repeat the model check, moderation, quota, budget,
claim, storage and usage of `createAssistant`.

## Decision

`Assistant.start` is the part of `respond` before the HTTP layer. It takes a
parsed turn and returns the answer's UI message chunks. `createAgUiHandler` and
`createResponsesHandler` in `better-supabase/ai-sdk/protocols` read their
protocol's request, call `start` and translate the chunks. Runs, messages and
usage stay in the `ai-chat` tables.

The caller comes from `resolve`, which reads the credentials. The user, and the
organization of an API key, are taken from that session after `resolve` returns,
so an app can't pass on a value from the body by mistake.

The stored chat is the history. AG-UI sends the whole message list with every
run and Open Responses allows earlier turns in `input`, but a client could change
them. AG-UI takes only the new message. Open Responses folds the earlier turns
and the instructions into the user's message as labelled text, so they carry no
more weight than what the user types.

An Open Responses `model` is the slug of a published agent, read as the caller.

The requests are validated with the checks in `protocols/input.ts` and not with a
schema library, because the library depends on none at run time. The tests
validate what the endpoints send against the published schemas.

## Alternatives considered

The `@ag-ui/core` and `@ag-ui/encoder` packages would add a dependency and a Zod
major for a format that is one `data:` line per event.

A model id as the `model` of Open Responses would let an API key pick any model
and skip the agent's instructions and tools.

## Consequences

A request the protocol allows and the assistant can't honor answers 400 instead
of being dropped, such as `tool_choice: "required"`. The official compliance
suite tests images and WebSocket mode, so it does not pass in full.
