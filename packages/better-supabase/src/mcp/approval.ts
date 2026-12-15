/**
 * The multi round-trip flow for a tool call that needs an approval (MCP
 * 2026-07-28, Multi Round-Trip Requests): the answer is an
 * `InputRequiredResult` with a URL-mode elicitation to the page where a person
 * decides, and the retry brings back `requestState`, which names the approval.
 *
 * `requestState` travels through the client, so everything in it is untrusted
 * until its HMAC checks out. The HMAC covers what the state is for and not only
 * what it holds: the server, the caller, the tenant, the tool and the
 * arguments. A state replayed for anything else does not verify. The authorizer
 * still decides the retry; a valid state only carries the approval id to it.
 */

import type { DbError } from "../core/errors.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { ApprovalOptions } from "../server/server-types.ts";
import type { Json } from "./json-rpc.ts";
import type { ToolResult } from "./protocol.ts";

import { base64ToText, toBase64Url } from "../core/base64.ts";
import { canonicalJson } from "../core/canonical-json.ts";
import { authorizationActorOf } from "../core/decision.ts";
import { dbError } from "../core/errors.ts";
import { encoder, hmacHex, timingSafeEqual } from "../core/hmac.ts";
import { jsonReplacer } from "../core/json.ts";
import { warnOnce } from "../core/warn-once.ts";
import { isObject } from "./json-rpc.ts";

/** The held call an approval page is opened for. */
export interface PendingApproval {
  /** The approval id the authorizer returned. */
  readonly id: string;
  readonly tool: string;
  /** The permission key the call needs. */
  readonly permission?: string;
}

/** How a held tool call asks a person to decide, through URL elicitation. */
export interface ApprovalElicitation {
  /**
   * The page where the approval is decided, opened by the client after the user
   * agrees. Use an `https:` URL without credentials or personal data, and let
   * the page sign its visitor in and check that they may see this approval: the
   * URL alone proves nothing.
   */
  readonly url: (approval: PendingApproval) => string | URL;
  /**
   * Signs `requestState` (HMAC-SHA-256). At least 32 bytes, the same on every
   * instance. Pass a list to rotate: the first signs, all of them verify.
   */
  readonly secret: string | readonly string[];
  /**
   * How long a `requestState` is accepted, in seconds. Defaults to 900. A call
   * retried while the approval is still open gets a new one.
   */
  readonly ttlSeconds?: number;
  /**
   * Records a `requestState` id and answers whether it was already recorded,
   * atomically (a unique insert, Redis `SET NX`), so each state resumes one
   * call. `expiresAt` is the epoch second after which the id can be forgotten.
   * Runs only after the signature checks out, and a throw refuses the call.
   * Without it, an approved call can be sent again until the state expires
   * unless the authorizer spends the approval.
   */
  readonly seen?: (id: string, expiresAt: number) => boolean | Promise<boolean>;
}

/** `ServerOptions.approval` for an MCP server. */
export interface McpApprovalOptions extends ApprovalOptions {
  /**
   * Answers a held `tools/call` with an `InputRequiredResult` for MCP
   * 2026-07-28 clients that declare URL elicitation. Without it, and for every
   * other client, the call returns a tool error with `APPROVAL_REQUIRED`.
   */
  readonly elicitation?: ApprovalElicitation;
}

/** The call a state is minted for and checked against. */
export interface ApprovalCall {
  readonly tool: string;
  readonly args: unknown;
  /** The server's RFC 9728 resource, so a shared secret can't cross servers. */
  readonly resource: string;
  readonly context: RequestContext | undefined;
}

/** An `InputRequiredResult` that asks for one URL elicitation. */
export interface ApprovalRequest {
  readonly resultType: "input_required";
  readonly inputRequests: {
    readonly approval: {
      readonly method: "elicitation/create";
      readonly params: {
        readonly mode: "url";
        readonly message: string;
        readonly url: string;
      };
    };
  };
  readonly requestState: string;
}

/** What a retried call brought back. */
export type ApprovalResume =
  /** No state, or one that expired: the call runs as a first call. */
  | { readonly kind: "none" }
  | { readonly kind: "resume"; readonly approval: string }
  | { readonly kind: "declined" }
  /** Forged, altered, replayed, or minted for another call or caller. */
  | { readonly kind: "refused" };

export interface ApprovalElicitor {
  /** The input request for a held call, or `undefined` when it can't be asked. */
  request(
    call: ApprovalCall,
    approval: PendingApproval,
    capabilities: unknown,
  ): Promise<ApprovalRequest | undefined>;
  resume(
    call: ApprovalCall,
    state: unknown,
    responses: unknown,
  ): Promise<ApprovalResume>;
}

/** The key of the input request in `inputRequests` and `inputResponses`. */
const INPUT_KEY = "approval";

/** Keeps these HMACs apart from any other use of the same secret. */
const DOMAIN = "better-supabase/mcp-approval/v1";
const VERSION = "v1";
const DEFAULT_TTL_SECONDS = 900;
const MIN_SECRET_BYTES = 32;

/** Longer than any state this module mints; a longer one is not ours. */
const MAX_STATE_LENGTH = 2048;
const LOOPBACK = new Set(["localhost", "127.0.0.1", "[::1]"]);

const nowSeconds = (): number => Math.floor(Date.now() / 1000);

/**
 * Who a state belongs to: the principal, their tenant and whoever acts for
 * them. `undefined` for a caller without an identity, which no state can be
 * bound to.
 */
function callerOf(context: RequestContext | undefined): Json | undefined {
  const principal = context?.actor?.id;

  if (principal === undefined) {
    return undefined;
  }

  const actor = authorizationActorOf(context?.claims);

  return {
    principal,
    tenant: context?.tenant ?? null,
    actor: actor
      ? { kind: actor.kind, id: actor.id, client: actor.clientId ?? null }
      : null,
  };
}

/** The text the HMAC covers, or `undefined` for a caller without an identity. */
function boundText(payload: string, call: ApprovalCall): string | undefined {
  const caller = callerOf(call.context);

  if (caller === undefined) {
    return undefined;
  }

  // Validated arguments may hold a bigint or a Temporal value.
  const args: unknown = JSON.parse(
    JSON.stringify(call.args ?? {}, jsonReplacer),
  );

  return canonicalJson([
    DOMAIN,
    payload,
    call.resource,
    caller,
    "tools/call",
    call.tool,
    args,
  ]);
}

interface StatePayload {
  readonly id: string;
  readonly approval: string;
  readonly exp: number;
}

function parsePayload(encoded: string): StatePayload | undefined {
  try {
    const value: unknown = JSON.parse(base64ToText(encoded));

    if (!isObject(value)) {
      return undefined;
    }

    const { id, approval, exp } = value;

    return typeof id === "string" &&
      typeof approval === "string" &&
      typeof exp === "number"
      ? { id, approval, exp }
      : undefined;
  } catch {
    return undefined;
  }
}

/** The page's URL when a client may open it, else `undefined`. */
function pageUrl(
  elicitation: ApprovalElicitation,
  approval: PendingApproval,
): string | undefined {
  try {
    const url = new URL(elicitation.url(approval));

    const secure =
      url.protocol === "https:" ||
      (url.protocol === "http:" && LOOPBACK.has(url.hostname));

    if (secure && url.username === "" && url.password === "") {
      return url.href;
    }
  } catch {
    // Reported below, with the URLs that parse and may not be opened.
  }

  warnOnce(
    "mcp-approval-url",
    "approval.elicitation.url must return an https URL without credentials (http is accepted for localhost). Held tool calls answer APPROVAL_REQUIRED instead.",
  );

  return undefined;
}

/** Whether the request declared URL-mode elicitation. */
const elicitsUrls = (capabilities: unknown): boolean =>
  isObject(capabilities) &&
  isObject(capabilities["elicitation"]) &&
  isObject(capabilities["elicitation"]["url"]);

const declined = (responses: unknown): boolean => {
  const response = isObject(responses) ? responses[INPUT_KEY] : undefined;

  return (
    isObject(response) &&
    (response["action"] === "decline" || response["action"] === "cancel")
  );
};

/**
 * The elicitor for `approval.elicitation`. Throws a `TypeError` for a secret
 * under 32 bytes or a lifetime that is not a positive number.
 */
export function approvalElicitor(
  elicitation: ApprovalElicitation,
): ApprovalElicitor {
  const secrets =
    typeof elicitation.secret === "string"
      ? [elicitation.secret]
      : [...elicitation.secret];

  const [signing] = secrets;

  if (
    signing === undefined ||
    secrets.some((secret) => encoder.encode(secret).length < MIN_SECRET_BYTES)
  ) {
    throw new TypeError(
      `approval.elicitation.secret must be at least ${MIN_SECRET_BYTES} bytes`,
    );
  }

  const ttl = elicitation.ttlSeconds ?? DEFAULT_TTL_SECONDS;

  if (!Number.isFinite(ttl) || ttl <= 0) {
    throw new TypeError(
      "approval.elicitation.ttlSeconds must be a positive number",
    );
  }

  const verified = async (
    call: ApprovalCall,
    state: string,
  ): Promise<StatePayload | undefined> => {
    const [version, encoded, mac, extra] = state.split(".");

    if (
      state.length > MAX_STATE_LENGTH ||
      version !== VERSION ||
      !encoded ||
      !mac ||
      extra !== undefined
    ) {
      return undefined;
    }

    const text = boundText(encoded, call);

    if (text === undefined) {
      return undefined;
    }

    const macs = await Promise.all(
      secrets.map((secret) => hmacHex(secret, text)),
    );

    // Every secret is compared, so timing doesn't tell which one matched.
    const matches = macs.filter((expected) => timingSafeEqual(expected, mac));

    return matches.length > 0 ? parsePayload(encoded) : undefined;
  };

  return {
    async request(call, approval, capabilities) {
      if (!elicitsUrls(capabilities)) {
        return;
      }

      const url = pageUrl(elicitation, approval);

      const payload = toBase64Url(
        JSON.stringify({
          id: crypto.randomUUID(),
          approval: approval.id,
          exp: nowSeconds() + Math.ceil(ttl),
        } satisfies StatePayload),
      );

      const text = boundText(payload, call);

      if (url === undefined || text === undefined) {
        return;
      }

      return {
        resultType: "input_required",
        inputRequests: {
          [INPUT_KEY]: {
            method: "elicitation/create",
            params: {
              mode: "url",
              message: `${call.tool} needs an approval. Open the page to see who decides, then continue.`,
              url,
            },
          },
        },
        requestState: `${VERSION}.${payload}.${await hmacHex(signing, text)}`,
      };
    },
    async resume(call, state, responses) {
      if (declined(responses)) {
        return { kind: "declined" };
      }

      if (state === undefined) {
        return { kind: "none" };
      }

      const payload =
        typeof state === "string" ? await verified(call, state) : undefined;

      if (payload === undefined) {
        return { kind: "refused" };
      }

      if (payload.exp <= nowSeconds()) {
        return { kind: "none" };
      }

      if (elicitation.seen) {
        try {
          if (await elicitation.seen(payload.id, payload.exp)) {
            return { kind: "refused" };
          }
        } catch {
          return { kind: "refused" };
        }
      }

      return { kind: "resume", approval: payload.approval };
    },
  };
}

/** The error for a retry that `resume` turned away. */
export function resumeError(
  kind: "declined" | "refused",
  tool: string,
): DbError {
  return kind === "declined"
    ? dbError("forbidden", `The approval of ${tool} was declined`, {
        code: "APPROVAL_DECLINED",
      })
    : dbError("invalid_request", "Invalid or expired requestState", {
        code: "REQUEST_STATE_INVALID",
      });
}

/**
 * The approval a failed call waits for, read from its Problem Details, or
 * `undefined` when the call did not end in `APPROVAL_REQUIRED` with an id.
 */
export function pendingApproval(
  tool: string,
  result: ToolResult,
): PendingApproval | undefined {
  const problem = result.structuredContent;

  if (
    result.isError !== true ||
    problem?.["code"] !== "APPROVAL_REQUIRED" ||
    !isObject(problem["approval"])
  ) {
    return undefined;
  }

  const { id } = problem["approval"];
  const permission = problem["permission"];

  return typeof id === "string"
    ? { id, tool, ...(typeof permission === "string" ? { permission } : {}) }
    : undefined;
}
