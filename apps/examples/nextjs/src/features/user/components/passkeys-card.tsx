"use client";

import {
  createMfaController,
  createPasskeyController,
} from "better-supabase/blocks/mfa";
import { useSessionChange } from "better-supabase/next/client";
import { useController } from "better-supabase/react";
import { KeyRoundIcon, Trash2Icon } from "lucide-react";
import { useExtracted, useFormatter } from "next-intl";

import { Button } from "@/components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { bsb } from "@/lib/supabase/client";
import { toast } from "@/lib/toast";

import { sessionChanged } from "../user-actions";

/**
 * Passkeys through two better-supabase 0.95 controllers:
 *
 * - `createPasskeyController` lists, registers and removes the user's sign-in
 *   passkeys (first factors, beta in Supabase Auth), which the passkey button
 *   on the sign-in page uses.
 * - `createMfaController`'s `registerPasskey` adds a passkey as an MFA factor,
 *   verified in the same call, so the session is `aal2` right after it and the
 *   step-up page offers it next to the authenticator code.
 *
 * Both read the browser client the `(app)` layout already loaded.
 */
export function PasskeysCard() {
  const t = useExtracted("security");
  const format = useFormatter();

  const refreshSession = useSessionChange(sessionChanged, undefined, {
    refreshToken: bsb.supabase,
  });

  const { view: passkeys } = useController(
    () =>
      createPasskeyController({
        passkey: bsb.supabase.auth.passkey,
        register: (credentials) =>
          bsb.supabase.auth.registerPasskey(credentials),
        auth: bsb.auth,
      }),
    [],
  );

  const { view: mfa } = useController(
    () => createMfaController({ mfa: bsb.supabase.auth.mfa, auth: bsb.auth }),
    [],
  );

  const mfaPasskeys = (mfa.factors ?? []).filter(
    (factor) => factor.type === "webauthn" && factor.verified,
  );

  const register = async () => {
    const result = await passkeys.register();

    if (result.ok) {
      toast.success(t("Passkey added"));
    } else {
      toast.error(t("The passkey wasn't added."));
    }
  };

  const registerFactor = async () => {
    const result = await mfa.registerPasskey({ name: t("Passkey") });

    if (!result.ok) {
      toast.error(t("The passkey wasn't added."));

      return;
    }

    // The session is `aal2` now; the server renders for the new token.
    await refreshSession();
    toast.success(t("Passkey added as a second factor"));
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle>{t("Passkeys")}</CardTitle>
        <CardDescription>
          {t(
            "Sign in with your device instead of a password, or use a passkey as your second factor.",
          )}
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-4">
        {passkeys.passkeys === undefined ? null : passkeys.passkeys.length ===
          0 ? (
          <p className="text-sm text-muted-foreground">
            {t("No sign-in passkeys yet.")}
          </p>
        ) : (
          <ul className="divide-y rounded-lg border">
            {passkeys.passkeys.map((passkey) => (
              <li
                key={passkey.id}
                className="flex items-center gap-3 px-3 py-2 text-sm"
              >
                <KeyRoundIcon className="size-4 text-muted-foreground" />
                <span className="flex-1">
                  {passkey.name ?? t("Passkey")}
                  <span className="block text-xs text-muted-foreground">
                    {t("Added {date}", {
                      date: format.dateTime(new Date(passkey.createdAt), {
                        dateStyle: "medium",
                      }),
                    })}
                  </span>
                </span>
                <Button
                  variant="ghost"
                  size="icon"
                  aria-label={t("Remove passkey")}
                  disabled={passkeys.pending}
                  onClick={() => {
                    void passkeys.remove(passkey.id);
                  }}
                >
                  <Trash2Icon />
                </Button>
              </li>
            ))}
          </ul>
        )}
        <div className="flex flex-wrap gap-2">
          <Button
            variant="outline"
            disabled={passkeys.pending}
            onClick={() => {
              void register();
            }}
          >
            {t("Add a sign-in passkey")}
          </Button>
          <Button
            variant="outline"
            disabled={mfa.pending || mfaPasskeys.length > 0}
            onClick={() => {
              void registerFactor();
            }}
          >
            {mfaPasskeys.length > 0
              ? t("Passkey is a second factor")
              : t("Use a passkey as second factor")}
          </Button>
        </div>
      </CardContent>
    </Card>
  );
}
