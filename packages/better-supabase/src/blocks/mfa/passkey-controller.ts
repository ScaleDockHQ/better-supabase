import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type { AuthReply } from "../auth-reply.ts";
import type { AuthPort, Controller } from "../controller.ts";

import { dbError } from "../../core/errors.ts";
import { err, ok } from "../../core/result.ts";
import { authResult } from "../auth-reply.ts";
import { defineController, whileSignedIn } from "../controller.ts";

/** A sign-in passkey as `auth.passkey.list()` returns it. */
export interface RawPasskey {
  readonly id: string;
  readonly friendly_name?: string;
  readonly created_at: string;
  readonly last_used_at?: string;
}

/**
 * `supabase.auth.passkey` of supabase-js 2.119 and later: the user's sign-in
 * passkeys (beta in Supabase Auth). These are first factors, apart from the MFA
 * passkeys of `auth.mfa.webauthn`.
 */
export interface PasskeyApi {
  list(): PromiseLike<AuthReply<readonly RawPasskey[]>>;
  update(params: {
    passkeyId: string;
    friendlyName: string;
  }): PromiseLike<AuthReply<unknown>>;
  delete(params: { passkeyId: string }): PromiseLike<AuthReply<unknown>>;
}

export interface Passkey {
  readonly id: string;
  readonly name: string | undefined;
  /** ISO 8601. */
  readonly createdAt: string;
  /** ISO 8601; `undefined` before the first sign-in with it. */
  readonly lastUsedAt: string | undefined;
}

export interface PasskeyControllerOptions {
  /** `supabase.auth.passkey` of the browser client. */
  readonly passkey: PasskeyApi;
  /**
   * `supabase.auth.registerPasskey`, bound to its client, which runs the
   * browser's `navigator.credentials.create()` and Auth's two steps. Without it
   * `register` reports unsupported.
   */
  readonly register?: (credentials?: {
    options?: { signal?: AbortSignal };
  }) => PromiseLike<AuthReply<unknown>>;
  readonly auth: AuthPort;
}

export interface PasskeySnapshot {
  /** `undefined` until the first load. */
  readonly passkeys: readonly Passkey[] | undefined;
  /** Whether a register, rename or remove call is in flight. */
  readonly pending: boolean;
  readonly error: DbError | undefined;
}

export interface PasskeyActions {
  /** Registers a passkey for the signed-in user through the browser. */
  readonly register: (input?: {
    readonly signal?: AbortSignal;
  }) => Promise<Result<true>>;
  readonly rename: (input: {
    readonly passkeyId: string;
    readonly name: string;
  }) => Promise<Result<true>>;
  readonly remove: (passkeyId: string) => Promise<Result<true>>;
  /** Forgets `error`. */
  readonly dismiss: () => void;
  readonly refresh: () => Promise<void>;
}

export type PasskeyController = Controller<PasskeySnapshot, PasskeyActions>;

const toPasskey = (raw: RawPasskey): Passkey => ({
  id: raw.id,
  name: raw.friendly_name === "" ? undefined : raw.friendly_name,
  createdAt: raw.created_at,
  lastUsedAt: raw.last_used_at,
});

/**
 * A user's sign-in passkeys for a security settings page: list, register,
 * rename and remove (beta in Supabase Auth, supabase-js 2.119 and later). Sign
 * in with one through `startPasskeySignIn` and `finishPasskeySignIn` from
 * `better-supabase/next/sign-in`, or `auth.signInWithPasskey()`.
 */
export function createPasskeyController(
  options: PasskeyControllerOptions,
): PasskeyController {
  const { passkey } = options;

  return defineController<PasskeySnapshot, PasskeyActions>(
    { passkeys: undefined, pending: false, error: undefined },
    (state) => {
      let ticket = 0;

      const refresh = async (): Promise<void> => {
        ticket += 1;
        const request = ticket;
        const listed = await authResult(() => passkey.list());

        if (request !== ticket) {
          return;
        }

        state.set(
          listed.ok
            ? { passkeys: listed.data.map(toPasskey) }
            : { error: listed.error },
        );
      };

      const run = async (
        call: () => PromiseLike<AuthReply<unknown>>,
      ): Promise<Result<true>> => {
        state.set({ pending: true, error: undefined });
        const result = await authResult(call);

        if (!result.ok) {
          state.set({ pending: false, error: result.error });

          return err(result.error);
        }

        state.set({ pending: false });
        await refresh();

        return ok(true);
      };

      return {
        actions: {
          refresh,
          dismiss: () => {
            state.set({ error: undefined });
          },
          register: (input) => {
            const { register } = options;

            if (!register) {
              const unsupported = dbError(
                "invalid_input",
                "Pass auth.registerPasskey to register sign-in passkeys",
                { code: "MFA_PASSKEY_REGISTER_UNSUPPORTED" },
              );

              state.set({ error: unsupported });

              return Promise.resolve(err(unsupported));
            }

            return run(() =>
              register(
                input?.signal === undefined
                  ? undefined
                  : { options: { signal: input.signal } },
              ),
            );
          },
          rename: ({ passkeyId, name }) =>
            run(() => passkey.update({ passkeyId, friendlyName: name })),
          remove: (passkeyId) => run(() => passkey.delete({ passkeyId })),
        },
        start: () =>
          whileSignedIn(options.auth, () => {
            void refresh();

            return;
          }),
      };
    },
  );
}
