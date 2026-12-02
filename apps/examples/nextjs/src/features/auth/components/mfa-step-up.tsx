"use client";

import { createStepUpController } from "better-supabase/blocks/mfa";
import { useSessionChange } from "better-supabase/next/client";
import { useController } from "better-supabase/react";
import { KeyRoundIcon } from "lucide-react";
import { useExtracted, useLocale } from "next-intl";
import { useRouter } from "next/navigation";
import { useState, useTransition } from "react";

import type { bsb } from "@/lib/supabase/client";

import { Button } from "@/components/ui/button";
import { FieldError } from "@/components/ui/field";
import { sessionChanged } from "@/features/user/user-actions";
import { localizedPath } from "@/i18n/routing";

import { safeNext } from "../safe-next";
import { CodeForm } from "./mfa-code-form";

/**
 * `createStepUpController` (better-supabase 0.95) lists the verified factors
 * and challenges one: a TOTP code, or a passkey registered as an MFA factor.
 * Either raises the session to `aal2`, which `checkAal` routes and the `mfa`
 * SQL module's `mfa_satisfied()` policies require. It loads with the browser
 * client, after the first paint.
 */
export function StepUpForm({ client }: { readonly client: typeof bsb }) {
  const t = useExtracted("auth");
  const locale = useLocale();
  const router = useRouter();
  const changeSession = useSessionChange(sessionChanged, router);
  const [error, setError] = useState<string | null>(null);
  const [pending, startTransition] = useTransition();

  const { view: stepUp } = useController(
    () =>
      createStepUpController({
        mfa: client.supabase.auth.mfa,
        auth: client.auth,
      }),
    [client],
  );

  const done = () => changeSession(safeNext(localizedPath(locale, "/")));

  const factors = stepUp.factors;
  const hasTotp = factors?.some((factor) => factor.type === "totp") ?? true;

  const hasPasskey =
    factors?.some((factor) => factor.type === "webauthn") ?? false;

  const verifyCode = (code: string) => {
    startTransition(async () => {
      setError(null);
      const totp = factors?.find((factor) => factor.type === "totp");
      const result = await stepUp.verify({ code, factorId: totp?.id });

      if (!result.ok) {
        setError(t("That code didn't work. Try the next one."));

        return;
      }

      await done();
    });
  };

  const verifyPasskey = () => {
    startTransition(async () => {
      setError(null);
      const result = await stepUp.verifyPasskey();

      if (!result.ok) {
        setError(t("That passkey didn't work. Try again or use a code."));

        return;
      }

      await done();
    });
  };

  // Nothing to verify: the session is already `aal2`, or the user has no
  // verified factor left.
  if (factors !== undefined && (stepUp.satisfied || factors.length === 0)) {
    return (
      <Button
        type="button"
        className="w-full"
        onClick={() => {
          router.push(safeNext(localizedPath(locale, "/")));
        }}
      >
        {t("Continue")}
      </Button>
    );
  }

  return (
    <div className="flex flex-col items-center gap-4">
      {hasTotp ? (
        <CodeForm
          pending={pending || stepUp.verifying}
          error={error}
          onVerify={verifyCode}
        />
      ) : null}
      {hasPasskey ? (
        <Button
          type="button"
          variant="outline"
          className="w-full"
          disabled={pending || stepUp.verifying}
          onClick={verifyPasskey}
        >
          <KeyRoundIcon />
          {t("Use a passkey")}
        </Button>
      ) : null}
      {!hasTotp && error ? <FieldError>{error}</FieldError> : null}
    </div>
  );
}
