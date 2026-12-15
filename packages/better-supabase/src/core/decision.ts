import { actorOf } from "../auth/actor.ts";
import { cloneValue, deepFreeze } from "./clone.ts";
import { isRecord } from "./guards.ts";

type JsonObject = Readonly<Record<string, unknown>>;

/**
 * Who acts for the principal on a request, from the verified token's `act`
 * chain or OAuth `client_id`: an agent, an OAuth client, a support session or
 * an impersonating admin. The principal stays the request's `subject`.
 */
export interface AuthorizationActor {
  readonly kind: "agent" | "oauth-client" | "support" | "impersonation";
  readonly id: string;
  /** The token's OAuth `client_id`, when it has one. */
  readonly clientId?: string;
  /** The `act` level the actor came from, with whoever acted before it. */
  readonly chain?: JsonObject;
  /**
   * The tools an agent may call: `act.tools` of a delegated token, or the tools
   * of an in-app run. `[]` is none. Unset for every other kind.
   */
  readonly tools?: readonly string[];
  /**
   * Whether an agent may only read: every agent whose token or run does not
   * allow writes. Unset for every other kind.
   */
  readonly readOnly?: boolean;
}

/**
 * The actor of verified claims, or `undefined` when the user acts alone. A
 * chain `actorOf` refuses never reaches here: the session is refused first.
 */
export function authorizationActorOf(
  claims: JsonObject | undefined,
): AuthorizationActor | undefined {
  if (claims === undefined) {
    return undefined;
  }

  const outcome = actorOf(claims);

  if (!outcome.ok || outcome.actor === undefined) {
    return undefined;
  }

  const { actor } = outcome;
  const client = claims["client_id"];
  const act = claims["act"];

  // SAFETY: cloneValue keeps the shape of a plain object.
  const chain = isRecord(act) ? (cloneValue(act) as JsonObject) : undefined;

  return {
    kind: actor.kind,
    id: actor.id,
    ...(typeof client === "string" && client !== ""
      ? { clientId: client }
      : {}),
    ...(chain === undefined ? {} : { chain: deepFreeze(chain) }),
    ...(actor.kind === "agent"
      ? { tools: Object.freeze([...actor.tools]), readOnly: actor.readOnly }
      : {}),
  };
}

/**
 * One authorization decision about a tool call: who it was for (the principal),
 * who asked (the actor), what it needed and how it ended.
 */
export interface DecisionEvent {
  /** The user the call is for, or `undefined` for an anonymous caller. */
  readonly principal: string | undefined;
  /** The agent or client acting for the principal; unset when the user acts. */
  readonly actor: AuthorizationActor | undefined;
  /** The permission key checked, or `undefined` for a public tool. */
  readonly permission: string | undefined;
  readonly outcome: "granted" | "denied" | "approval-required";
  /** Why the call was refused or held. */
  readonly reason?: string;
  /** The tool's name. */
  readonly tool: string;
  /** `RequestContext.requestId`, when the request has one. */
  readonly requestId?: string;
}

/**
 * Receives every decision (`onDecision`). It only observes: a throw or a
 * rejected promise is dropped and never changes the call.
 */
export type DecisionSink = (event: DecisionEvent) => void | PromiseLike<void>;

/**
 * The wire key of a decision's permission: the authorizer's `key`, else the
 * value as text. A key that cannot be read is left out, never thrown.
 */
export function decisionKey(
  authorizer: { key(permission: never): string } | undefined,
  permission: unknown,
): string | undefined {
  if (permission === undefined) {
    return undefined;
  }

  try {
    // SAFETY: the permission came from the same authorizer's tool definition.
    return authorizer?.key(permission as never) ?? String(permission);
  } catch {
    return undefined;
  }
}

/** Calls `sink` with `event`, dropping whatever it throws or rejects with. */
export function emitDecision(
  sink: DecisionSink | undefined,
  event: DecisionEvent,
): void {
  if (sink === undefined) {
    return;
  }

  try {
    const pending = sink(Object.freeze({ ...event }));

    if (pending !== undefined) {
      Promise.resolve(pending).catch(() => {
        // A sink never changes the result.
      });
    }
  } catch {
    // A sink never changes the result.
  }
}

/** The tool a `ToolTracer` wraps. */
export interface TracedTool {
  readonly name: string;
  /** The model's tool call id, when the caller has one. */
  readonly callId?: string;
}

/**
 * Runs one tool call inside a span, such as the GenAI `execute_tool <name>`
 * span `traceToolCalls` from `better-supabase/otel` starts. It must return what
 * `run` returns and rethrow what it throws.
 */
export type ToolTracer = <T>(
  tool: TracedTool,
  run: () => Promise<T>,
) => Promise<T>;
