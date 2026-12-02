"use server";

import type {
  ActionResult,
  ExistingAccount,
  SignedIn,
} from "better-supabase/next";
import type {
  PasskeyChallenge,
  PasskeyCredentialJSON,
} from "better-supabase/next/sign-in";

import { dbError, err } from "better-supabase";
import { createAuthFlows } from "better-supabase/next/sign-in";
import { botIdCheck } from "better-supabase/vercel-security";
import { checkBotId } from "botid/server";
import { hasLocale } from "next-intl";
import { headers } from "next/headers";

import { localizedPath, routing } from "@/i18n/routing";
import { bsbCore } from "@/lib/supabase/server-core";

const botCheck = botIdCheck({ checkBotId });

function homeOf(locale: string): string {
  // A literal `/en` would teach the client's route predictor that the first
  // path segment is the locale, so `/my-work` would prefetch the root page
  // (EX-1511); `localizedPath` leaves the default locale unprefixed.
  return localizedPath(
    hasLocale(routing.locales, locale) ? locale : routing.defaultLocale,
    "/",
  );
}

/**
 * Signs in on the server: one Auth call, the session cookies on this response,
 * and the verified session stored for the next render.
 */
export async function signInWithPassword(input: {
  readonly email: string;
  readonly password: string;
  readonly next: string | null;
  readonly locale: string;
}): Promise<ActionResult<SignedIn>> {
  return createAuthFlows(bsbCore).signInWithPassword(
    { email: input.email, password: input.password, next: input.next },
    { fallback: homeOf(input.locale) },
  );
}

/**
 * Signs up on the server once BotID's verdict says a person sent the form (the
 * sign-up form starts BotID for this POST). `full_name` goes to
 * `raw_user_meta_data`, which the profiles module copies into the profile. The
 * confirmation link lands on `/api/auth/callback`, which exchanges its code.
 */
export async function signUp(input: {
  readonly email: string;
  readonly password: string;
  readonly fullName: string;
  readonly locale: string;
}): Promise<ActionResult<SignedIn | ExistingAccount | null>> {
  const blocked = await botCheck();

  if (blocked) {
    return err(blocked);
  }

  const origin = (await headers()).get("origin");

  if (origin === null) {
    return err(dbError("invalid_input", "The request has no origin"));
  }

  const home = homeOf(input.locale);

  return createAuthFlows(bsbCore).signUp(
    {
      email: input.email,
      password: input.password,
      data: { full_name: input.fullName },
      redirectTo: `${origin}/api/auth/callback`,
      next: home,
    },
    { fallback: home },
  );
}

/**
 * Starts a passkey sign-in (better-supabase 0.95): Auth returns a challenge and
 * the WebAuthn request options the browser passes to
 * `navigator.credentials.get`. Passkey sign-in is in beta in Supabase Auth; a
 * server without it answers with an error the button shows.
 */
export async function startPasskeySignIn(): Promise<
  ActionResult<PasskeyChallenge>
> {
  return createAuthFlows(bsbCore).startPasskeySignIn();
}

/**
 * Verifies the browser's assertion and commits the session cookies on this
 * response, like `signInWithPassword`.
 */
export async function finishPasskeySignIn(input: {
  readonly challengeId: string;
  readonly credential: PasskeyCredentialJSON;
  readonly next: string | null;
  readonly locale: string;
}): Promise<ActionResult<SignedIn>> {
  return createAuthFlows(bsbCore).finishPasskeySignIn(
    {
      challengeId: input.challengeId,
      credential: input.credential,
      next: input.next,
    },
    { fallback: homeOf(input.locale) },
  );
}
