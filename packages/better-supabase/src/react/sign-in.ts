"use client";

import type {
  Provider,
  SignInWithOAuthCredentials,
  SignInWithPasswordlessCredentials,
  SupabaseClient,
  VerifyOtpParams,
} from "@supabase/supabase-js";

import { useContext, useLayoutEffect, useMemo, useRef, useState } from "react";

import type { AuthLinkError } from "../client/native/auth-link.ts";

import { ClientContext } from "./hooks.ts";

type AuthApi = Pick<
  SupabaseClient["auth"],
  | "signInWithPassword"
  | "signInWithOtp"
  | "verifyOtp"
  | "signInWithOAuth"
  | "signOut"
>;

export interface AuthHookOptions {
  /** A supabase-js client for apps without `<BetterSupabaseProvider>`. */
  readonly client?: { readonly auth: AuthApi };
  /** Called after a call succeeds, e.g. to navigate. */
  readonly onSuccess?: () => void;
}

export interface PendingState {
  /** A call is in flight. */
  readonly pending: boolean;
  /** The last call's error; cleared when the next call starts. */
  readonly error: AuthLinkError | undefined;
}

export interface SignIn extends PendingState {
  readonly password: (credentials: {
    readonly email: string;
    readonly password: string;
  }) => Promise<AuthLinkError | undefined>;
  /** Sends a magic link or a one-time code to an email or a phone. */
  readonly otp: (
    credentials: SignInWithPasswordlessCredentials,
  ) => Promise<AuthLinkError | undefined>;
  /** Checks the code `otp` sent. */
  readonly verifyOtp: (
    params: VerifyOtpParams,
  ) => Promise<AuthLinkError | undefined>;
  /** Starts the OAuth redirect. In a browser the page navigates away. */
  readonly oauth: (
    provider: Provider,
    options?: SignInWithOAuthCredentials["options"],
  ) => Promise<AuthLinkError | undefined>;
}

export interface SignOut extends PendingState {
  readonly signOut: (options?: {
    readonly scope?: "global" | "local" | "others";
  }) => Promise<AuthLinkError | undefined>;
}

function useAuthApi(options: AuthHookOptions, hook: string): AuthApi {
  const context = useContext(ClientContext);
  const auth = options.client?.auth ?? context?.client.supabase.auth;

  if (!auth) {
    throw new Error(
      `better-supabase: ${hook} needs <BetterSupabaseProvider client={bsb}> or { client: supabase }`,
    );
  }

  return auth;
}

/**
 * Runs auth calls with `pending` and `error` state; the latest call owns the
 * state.
 */
export function usePending(options: {
  readonly onSuccess?: (() => void) | undefined;
}): {
  readonly state: PendingState;
  readonly run: (
    call: () => Promise<{ readonly error: AuthLinkError | null }>,
  ) => Promise<AuthLinkError | undefined>;
} {
  const [state, setState] = useState<PendingState>({
    pending: false,
    error: undefined,
  });

  // `run` is called from event handlers, where an Effect Event may not be
  // called, so the latest options live in a ref written after each render.
  const latest = useRef({ call: 0, options });
  useLayoutEffect(() => {
    latest.current.options = options;
  });

  const run = useMemo(
    () =>
      async (call: () => Promise<{ readonly error: AuthLinkError | null }>) => {
        latest.current.call += 1;
        const id = latest.current.call;
        setState({ pending: true, error: undefined });
        let error: AuthLinkError | null;

        try {
          ({ error } = await call());
        } catch (cause) {
          if (id === latest.current.call) {
            setState({ pending: false, error: undefined });
          }

          throw cause;
        }

        if (id === latest.current.call) {
          setState({ pending: false, error: error ?? undefined });
        }

        if (!error) {
          latest.current.options.onSuccess?.();
        }

        return error ?? undefined;
      },
    [],
  );

  return { state, run };
}

/**
 * Sign-in calls with `pending` and `error` state. The session lands in the
 * client's auth store, so `useAuth()` updates on its own.
 *
 * ```tsx
 * const signIn = useSignIn({ onSuccess: () => router.push("/") });
 * <button
 *   disabled={signIn.pending}
 *   onClick={() => signIn.password({ email, password })}
 * />;
 * ```
 */
export function useSignIn(options: AuthHookOptions = {}): SignIn {
  const auth = useAuthApi(options, "useSignIn");
  const { state, run } = usePending(options);

  const calls = useMemo(
    () => ({
      password: (credentials: {
        readonly email: string;
        readonly password: string;
      }) => run(() => auth.signInWithPassword({ ...credentials })),
      otp: (credentials: SignInWithPasswordlessCredentials) =>
        run(() => auth.signInWithOtp(credentials)),
      verifyOtp: (params: VerifyOtpParams) => run(() => auth.verifyOtp(params)),
      oauth: (
        provider: Provider,
        oauthOptions?: SignInWithOAuthCredentials["options"],
      ) =>
        run(() =>
          auth.signInWithOAuth(
            oauthOptions ? { provider, options: oauthOptions } : { provider },
          ),
        ),
    }),
    [auth, run],
  );

  return { ...state, ...calls };
}

/**
 * `auth.signOut()` with `pending` and `error` state. The provider clears cached
 * queries.
 */
export function useSignOut(options: AuthHookOptions = {}): SignOut {
  const auth = useAuthApi(options, "useSignOut");
  const { state, run } = usePending(options);

  const signOut = useMemo(
    () =>
      (signOutOptions?: { readonly scope?: "global" | "local" | "others" }) =>
        run(() =>
          auth.signOut(signOutOptions ? { ...signOutOptions } : undefined),
        ),
    [auth, run],
  );

  return { ...state, signOut };
}
