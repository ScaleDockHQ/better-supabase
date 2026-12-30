import type { Assistant } from "../chat/assistant-types.ts";
import type { AgUiEvent, AgUiState } from "./ag-ui-events.ts";
import type { ProtocolCaller, ProtocolHandlerOptions } from "./caller.ts";

import { statusProblem } from "../../core/problem.ts";
import { agUiEvents } from "./ag-ui-events.ts";
import { parseAgUiInput } from "./ag-ui-input.ts";
import { abortWith, admit, eventStream } from "./caller.ts";
import { ProtocolInputError } from "./input.ts";

export interface AgUiHandlerOptions<
  Caller extends ProtocolCaller = ProtocolCaller,
> extends ProtocolHandlerOptions<Caller> {
  /** The assistant of the chat route; its checks, storage and usage apply. */
  readonly assistant: Pick<Assistant, "start">;
  /** The agent a new thread is made for, as the chat's `agentId`. */
  readonly agentId?: string | ((caller: Caller) => string | undefined);
  /**
   * The state the front end shares with the agent, changed after each tool
   * call. Without it the endpoint sends no state events.
   */
  readonly state?: AgUiState;
}

const encode = (event: AgUiEvent): string =>
  `data: ${JSON.stringify(event)}\n\n`;

/**
 * An AG-UI 1.0 endpoint over the assistant: `POST` a `RunAgentInput`, read the
 * events. A thread is a chat and its stored messages are the history. A tool
 * that needs approval ends the run with an interrupt, and only the signed-in
 * user can resolve it: an API key, an OAuth client or an agent gets 403. The
 * run stops when the client leaves.
 */
export function createAgUiHandler<
  Caller extends ProtocolCaller = ProtocolCaller,
>(
  options: AgUiHandlerOptions<Caller>,
): (request: Request) => Promise<Response> {
  return async (request) => {
    const admitted = await admit(request, options);

    if (admitted instanceof Response) {
      return admitted;
    }

    const { caller, context, body } = admitted;
    let input: ReturnType<typeof parseAgUiInput>;

    try {
      input = parseAgUiInput(body);
    } catch (cause) {
      if (cause instanceof ProtocolInputError) {
        return statusProblem(400, { detail: cause.message });
      }

      throw cause;
    }

    const abort = abortWith(request);

    const agentId =
      typeof options.agentId === "function"
        ? options.agentId(caller)
        : options.agentId;

    const { message, decisions, outputs } = input;

    const answer = await options.assistant.start(
      {
        id: input.threadId,
        ...(message === undefined
          ? {}
          : {
              message: {
                id: message.id,
                role: "user",
                parts: [{ type: "text", text: message.text }],
              },
            }),
      },
      context,
      {
        signal: abort.signal,
        requireSettled: true,
        ...(agentId === undefined ? {} : { newChat: { agentId } }),
        ...(message === undefined ? { continue: { decisions, outputs } } : {}),
        ...(input.clientTools === undefined
          ? {}
          : { clientTools: input.clientTools }),
        caller: {
          protocol: "ag-ui",
          context: input.context,
          ...(input.state === undefined ? {} : { state: input.state }),
          ...(input.forwardedProps === undefined
            ? {}
            : { forwardedProps: input.forwardedProps }),
        },
      },
    );

    return answer instanceof Response
      ? answer
      : eventStream(agUiEvents(answer, input, options.state), encode, abort);
  };
}
