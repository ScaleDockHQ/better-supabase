import type { AuthState } from "../auth/resolve.ts";
import type { IdempotencyClaims } from "../core/idempotent-write.ts";
import type { Settled } from "../server/respond.ts";

import { dbError } from "../core/errors.ts";
import { sha256Hex } from "../core/sha256.ts";

/**
 * The form field (or input property) that carries a submit's idempotency key.
 * The `$` keeps it apart from the action's own fields; it is removed before the
 * input schema runs.
 */
export const IDEMPOTENCY_FIELD = "$idempotencyKey";

/** The longest key, as for the `Idempotency-Key` header. */
const KEY_MAX = 255;

/**
 * The input (`FormData` or a plain object) without `IDEMPOTENCY_FIELD`, and the
 * key it carried.
 */
export function splitIdempotencyKey(
  input: unknown,
): readonly [unknown, string | undefined] {
  if (input instanceof FormData) {
    const key = input.get(IDEMPOTENCY_FIELD);

    if (key === null) {
      return [input, undefined];
    }

    const rest = new FormData();

    for (const [name, value] of input) {
      if (name !== IDEMPOTENCY_FIELD) {
        rest.append(name, value);
      }
    }

    return [rest, typeof key === "string" ? key : undefined];
  }

  if (
    input === null ||
    typeof input !== "object" ||
    Array.isArray(input) ||
    !Object.hasOwn(input, IDEMPOTENCY_FIELD)
  ) {
    return [input, undefined];
  }

  // SAFETY: checked above to be a plain, non-null object.
  const { [IDEMPOTENCY_FIELD]: key, ...rest } = input as Record<
    string,
    unknown
  >;

  return [rest, typeof key === "string" ? key : undefined];
}

/** One action call's claim on its key, for `settleOnce`. */
export interface ActionClaim {
  readonly claims: IdempotencyClaims;
  readonly key: string;
  /** The caller and tenant: one user's key never replays another's result. */
  readonly scope: string;
  /** The action's name and its validated input and bound arguments. */
  readonly fingerprint: string;
}

/**
 * The claim for a call that sent a key to an action with `idempotent` set, or
 * `undefined` when either is missing: the call then runs as before.
 */
export async function actionClaim(input: {
  readonly claims: IdempotencyClaims | undefined;
  readonly name: string | undefined;
  readonly key: string | undefined;
  readonly auth: AuthState;
  readonly tenant: string | undefined;
  readonly args: unknown;
}): Promise<ActionClaim | undefined> {
  const { claims, name, key } = input;

  if (!claims || name === undefined || key === undefined) {
    return undefined;
  }

  const caller = input.auth.kind === "user" ? input.auth.user.id : "anon";

  return {
    claims,
    key,
    scope: `action:${caller}:${input.tenant ?? ""}`,
    fingerprint: await sha256Hex(`${name}\n${JSON.stringify(input.args)}`),
  };
}

/**
 * Runs `settle` at most once per claimed key: a repeat with the same key and
 * input gets the first call's data back without running again (a form that
 * `useOffline` replays, a double submit), a repeat that overlaps the first
 * answers `conflict`, and the same key with another input answers `validation`.
 * A failed call releases the key so the user can retry. A `redirect()` or
 * `notFound()` thrown by the action keeps the key until its lock expires, so
 * return data instead of redirecting from an idempotent action.
 */
export async function settleOnce(
  claim: ActionClaim | undefined,
  settle: () => Promise<Settled>,
): Promise<Settled> {
  if (!claim) {
    return settle();
  }

  const { claims, key, scope } = claim;

  if (key === "" || key.length > KEY_MAX) {
    return {
      ok: false,
      error: dbError(
        "invalid_input",
        `${IDEMPOTENCY_FIELD} must have 1 to ${String(KEY_MAX)} characters`,
        { hint: "IDEMPOTENCY_KEY_INVALID" },
      ),
    };
  }

  const began = await claims.begin({
    key,
    fingerprint: claim.fingerprint,
    scope,
  });

  if (!began.ok) {
    return { ok: false, error: began.error };
  }

  const { state, holder } = began.data;

  switch (state) {
    case "replay": {
      return { ok: true, data: began.data.body };
    }

    case "running": {
      return {
        ok: false,
        error: dbError(
          "conflict",
          "A call with this idempotency key is still running",
          { hint: "IDEMPOTENCY_KEY_IN_USE" },
        ),
      };
    }

    case "mismatch": {
      return {
        ok: false,
        error: dbError(
          "validation",
          "This idempotency key was used for a different call",
          {
            hint: "IDEMPOTENCY_KEY_REUSED",
            issues: [
              {
                message: "Use a new key for a new submit",
                path: [IDEMPOTENCY_FIELD],
              },
            ],
          },
        ),
      };
    }

    case "started": {
      break;
    }

    default: {
      const unknown: never = state;
      throw new TypeError(`Unknown idempotency state ${String(unknown)}`);
    }
  }

  // `begin` returns the holder token whenever the state is `started`.
  const token = holder!;
  const settled = await settle();

  await (settled.ok
    ? claims.complete({
        key,
        holder: token,
        status: 200,
        body: settled.data,
        scope,
      })
    : claims.release({ key, holder: token, scope }));

  return settled;
}
