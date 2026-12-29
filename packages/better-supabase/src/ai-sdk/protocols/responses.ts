import type { Agent, Agents } from "../../blocks/agents/agents.ts";
import type { AiChatRecord } from "../../blocks/ai-chat/ai-chat.ts";
import type { Assistant, AssistantContext } from "../chat/assistant-types.ts";
import type { ProtocolCaller, ProtocolHandlerOptions } from "./caller.ts";
import type { ResponsesEvent } from "./responses-events.ts";
import type { ResponsesInput } from "./responses-input.ts";

import { isRecord } from "../../core/guards.ts";
import { abortWith, admit, eventStream } from "./caller.ts";
import { ProtocolInputError } from "./input.ts";
import { responsesEvents } from "./responses-events.ts";
import { parseResponsesInput } from "./responses-input.ts";

/** The caller of a response, with the agents it can see. */
export interface ResponsesCaller extends ProtocolCaller {
  /** The agents block under the caller, so only agents it may use resolve. */
  readonly agents: Pick<Agents, "bySlug">;
}

export interface ResponsesHandlerOptions<
  Caller extends ResponsesCaller = ResponsesCaller,
> extends ProtocolHandlerOptions<Caller> {
  /** The assistant of the chat route; its checks, storage and usage apply. */
  readonly assistant: Pick<Assistant, "start">;
}

/** An Open Responses error body. */
interface ErrorPayload {
  readonly type: string;
  readonly code: string | null;
  readonly message: string;
  readonly param: string | null;
}

const TYPES: Readonly<Record<number, string>> = {
  404: "not_found",
  429: "too_many_requests",
};

function errorResponse(
  status: number,
  error: Omit<ErrorPayload, "type">,
  headers?: Headers,
): Response {
  const type =
    TYPES[status] ?? (status >= 500 ? "server_error" : "invalid_request");

  return Response.json(
    { error: { type, ...error } },
    { status, ...(headers === undefined ? {} : { headers }) },
  );
}

/** A problem response of the library as an Open Responses error. */
async function fromProblem(response: Response): Promise<Response> {
  const isProblem =
    response.headers.get("content-type")?.startsWith("application/problem") ??
    false;

  if (!isProblem) {
    return response;
  }

  const problem: unknown = await response.json().catch(() => undefined);
  const fields = isRecord(problem) ? problem : {};
  const { detail, title, code } = fields;
  const headers = new Headers(response.headers);
  headers.delete("content-type");
  headers.delete("content-length");

  return errorResponse(
    response.status,
    {
      code: typeof code === "string" ? code : null,
      message: String(detail ?? title ?? "The request failed."),
      param: null,
    },
    headers,
  );
}

const notFound = (param: string, code: string, message: string): Response =>
  errorResponse(404, { code, message, param });

/** The agent `model` names, when the caller may run it. */
async function agentOf(
  caller: ResponsesCaller,
  context: AssistantContext,
  slug: string,
): Promise<Agent | Response> {
  const missing = notFound(
    "model",
    "model_not_found",
    "No published agent has this name.",
  );

  if (context.organizationId === null) {
    return missing;
  }

  const found = await caller.agents.bySlug({
    organizationId: context.organizationId,
    slug,
  });

  if (!found.ok) {
    return found.error.kind === "not_found"
      ? missing
      : errorResponse(500, {
          code: null,
          message: "The agent could not be read.",
          param: null,
        });
  }

  const agent = found.data;

  return agent.publishedVersion === undefined ||
    agent.archivedAt !== undefined ||
    agent.organizationId !== context.organizationId
    ? missing
    : agent;
}

/** The chat a `previous_response_id` continues. */
async function previousChat(
  context: AssistantContext,
  runId: string,
  agent: Agent,
): Promise<AiChatRecord | Response> {
  const missing = notFound(
    "previous_response_id",
    "previous_response_not_found",
    "No response has this id.",
  );

  const run = await context.chats.runs.get(runId);

  if (!run.ok || run.data.chatId === undefined) {
    return missing;
  }

  const chat = await context.chats.chats.get(run.data.chatId);

  // A response made with `store: false` can't be continued.
  if (!chat.ok || chat.data.temporary) {
    return missing;
  }

  if (chat.data.agentId !== agent.id) {
    return errorResponse(400, {
      code: "model_mismatch",
      message: "The previous response came from another agent.",
      param: "model",
    });
  }

  return chat.data.leafId === run.data.assistantMessageId
    ? chat.data
    : errorResponse(409, {
        code: "previous_response_not_latest",
        message: "Only the last response of a conversation can be continued.",
        param: "previous_response_id",
      });
}

const bodyOf = (chatId: string, { text }: ResponsesInput): unknown => ({
  id: chatId,
  ...(text.length === 0
    ? {}
    : {
        message: {
          id: crypto.randomUUID(),
          role: "user",
          parts: text.map((part) => ({ type: "text", text: part })),
        },
      }),
});

/** The response without a stream, once it is finished. */
async function completed(
  events: AsyncGenerator<ResponsesEvent, void>,
): Promise<Response> {
  let last: ResponsesEvent | undefined;

  for await (const event of events) {
    last = event;
  }

  const response = last?.response;

  return response === undefined || response.status === "failed"
    ? Response.json(
        {
          error: {
            type: "model_error",
            code: "model_error",
            message: response?.error?.message ?? "The answer failed.",
            param: null,
          },
        },
        { status: 500 },
      )
    : Response.json(response);
}

/**
 * `POST /v1/responses` of the Open Responses specification (2026-04-24) over
 * the assistant: an OpenAI-style client calls a published agent by its slug as
 * the `model`. The user and the tenant come from the caller's session, a
 * response is a run of the `ai-chat` block, and `previous_response_id`
 * continues its chat. A tool that needs approval ends the response as
 * `incomplete` with the reason `approval_required`: only a person decides it,
 * in the app.
 */
export function createResponsesHandler<
  Caller extends ResponsesCaller = ResponsesCaller,
>(
  options: ResponsesHandlerOptions<Caller>,
): (request: Request) => Promise<Response> {
  return async (request) => {
    const admitted = await admit(request, options);

    if (admitted instanceof Response) {
      return fromProblem(admitted);
    }

    const { caller, context, body } = admitted;
    let input: ResponsesInput;

    try {
      input = parseResponsesInput(body);
    } catch (cause) {
      if (cause instanceof ProtocolInputError) {
        return errorResponse(
          cause.code === "previous_response_not_found" ? 404 : 400,
          { code: cause.code, message: cause.message, param: cause.param },
        );
      }

      throw cause;
    }

    const agent = await agentOf(caller, context, input.echo.model);

    if (agent instanceof Response) {
      return agent;
    }

    const previous =
      input.previousRunId === undefined
        ? undefined
        : await previousChat(context, input.previousRunId, agent);

    if (previous instanceof Response) {
      return previous;
    }

    const abort = abortWith(request);

    const answer = await options.assistant.start(
      bodyOf(previous?.id ?? crypto.randomUUID(), input),
      context,
      {
        signal: abort.signal,
        newChat: {
          agentId: agent.id,
          ...(input.echo.store ? {} : { temporary: true }),
        },
        ...(input.outputs.length === 0
          ? {}
          : { continue: { outputs: input.outputs } }),
        ...(input.clientTools === undefined
          ? {}
          : { clientTools: input.clientTools }),
        caller: { protocol: "open-responses", settings: input.settings },
      },
    );

    if (answer instanceof Response) {
      return fromProblem(answer);
    }

    const events = responsesEvents(answer, input.echo);

    if (!input.stream) {
      return completed(events);
    }

    return eventStream(withDone(events), encode, abort);
  };
}

type Frame = ResponsesEvent | "[DONE]";

async function* withDone(
  events: AsyncGenerator<ResponsesEvent, void>,
): AsyncGenerator<Frame, void> {
  yield* events;
  yield "[DONE]";
}

const encode = (frame: Frame): string =>
  frame === "[DONE]"
    ? "data: [DONE]\n\n"
    : `event: ${frame.type}\ndata: ${JSON.stringify(frame)}\n\n`;
