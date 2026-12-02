"use client";

import type { PasskeyCredentialJSON } from "better-supabase/next/sign-in";

import { KeyRoundIcon } from "lucide-react";
import { useExtracted, useLocale } from "next-intl";
import { useRouter } from "next/navigation";
import { useState, useTransition } from "react";

import { Button } from "@/components/ui/button";
import { FieldError } from "@/components/ui/field";
import { isLocalizedRoute } from "@/i18n/navigation";
import { localizedPath } from "@/i18n/routing";

import { finishPasskeySignIn, startPasskeySignIn } from "../auth-actions";

/**
 * Signs in with a passkey as the first factor (better-supabase 0.95). Both
 * steps are Server Actions, so the session cookies are written on the server;
 * the browser only runs the WebAuthn ceremony in between. A cancelled prompt
 * shows nothing.
 */
export function PasskeySignInButton() {
  const t = useExtracted("auth");
  const locale = useLocale();
  const router = useRouter();
  const [error, setError] = useState<string | null>(null);
  const [pending, startTransition] = useTransition();

  const signIn = () => {
    startTransition(async () => {
      setError(null);

      const started = await startPasskeySignIn();

      if (!started.ok) {
        setError(t("Passkey sign-in isn't available right now."));

        return;
      }

      let credential: Credential | null;

      try {
        credential = await navigator.credentials.get({
          // SAFETY: Auth returns WebAuthn request options JSON, which
          // `PasskeyRequestOptionsJSON` types only as far as the server reads it.
          publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(
            started.data.options as PublicKeyCredentialRequestOptionsJSON,
          ),
        });
      } catch {
        // The user closed the prompt or has no passkey for this site.
        return;
      }

      if (!(credential instanceof PublicKeyCredential)) {
        return;
      }

      const signed = await finishPasskeySignIn({
        challengeId: started.data.challengeId,
        // SAFETY: `toJSON()` of an assertion is an AuthenticationResponseJSON.
        credential: credential.toJSON() as PasskeyCredentialJSON,
        next: new URLSearchParams(window.location.search).get("next"),
        locale,
      });

      if (!signed.ok) {
        setError(
          t("That passkey didn't work. Try again or use your password."),
        );

        return;
      }

      const target = signed.data.redirectTo;

      router.replace(
        isLocalizedRoute(target) ? target : localizedPath(locale, "/"),
      );
    });
  };

  return (
    <>
      <Button
        type="button"
        variant="outline"
        className="w-full"
        disabled={pending}
        onClick={signIn}
      >
        <KeyRoundIcon />
        {t("Sign in with a passkey")}
      </Button>
      {error ? <FieldError>{error}</FieldError> : null}
    </>
  );
}
