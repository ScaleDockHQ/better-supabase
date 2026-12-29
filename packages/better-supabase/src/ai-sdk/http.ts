import { UI_MESSAGE_STREAM_HEADERS } from "ai";

import { dbError } from "../core/errors.ts";
import { problemResponse } from "../core/problem.ts";

/** A 400 problem response for a malformed chat request. */
export function badRequest(message: string): Response {
  return problemResponse(
    dbError("invalid_request", message, { code: "AI_CHAT_BAD_REQUEST" }),
  );
}

/** The JSON body of a request, or `undefined` when it is not JSON. */
export async function getJson(request: Request): Promise<unknown> {
  try {
    return await request.json();
  } catch {
    return undefined;
  }
}

/**
 * Hands work that outlives the response to the platform's `waitUntil`. The work
 * has already started, so it also runs on a server that has none; there nothing
 * awaits it, and `onError` gets a rejection that would otherwise be unhandled
 * and end a Node process.
 */
export function afterResponse(
  waitUntil: ((promise: Promise<unknown>) => void) | undefined,
  work: Promise<unknown>,
  onError?: (error: unknown) => void,
): void {
  if (waitUntil === undefined) {
    work.catch((error: unknown) => {
      onError?.(error);
    });

    return;
  }

  waitUntil(work);
}

/**
 * A UI message stream as a response, with extra headers such as the workflow
 * run id.
 */
export function sse(
  stream: ReadableStream<string>,
  headers: Readonly<Record<string, string>> = {},
): Response {
  return new Response(stream.pipeThrough(new TextEncoderStream()), {
    headers: { ...UI_MESSAGE_STREAM_HEADERS, ...headers },
  });
}
