"use client";

import type { ComponentType } from "react";

import { useExtracted } from "next-intl";
import { useEffect, useState } from "react";

import type { bsb } from "@/lib/supabase/client";

import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { getBrowserClient } from "@/lib/supabase/load-client";

import { CodeForm } from "./mfa-code-form";

/** Outside the component: the React Compiler can't lower `import()`. */
const loadStepUp = async (): Promise<Loaded> => {
  const [client, { StepUpForm }] = await Promise.all([
    getBrowserClient(),
    import("./mfa-step-up"),
  ]);

  return { client, StepUpForm };
};

interface Loaded {
  readonly client: typeof bsb;
  readonly StepUpForm: ComponentType<{ readonly client: typeof bsb }>;
}

/**
 * The second step of sign-in: raises the session from `aal1` to `aal2`. The
 * browser client and the step-up controller load after the first paint, so the
 * sign-in routes ship neither in their first load; until then the code field
 * renders disabled.
 */
export function MfaChallengeForm() {
  const t = useExtracted("auth");
  const [loaded, setLoaded] = useState<Loaded | null>(null);

  useEffect(() => {
    let live = true;

    const run = async (): Promise<void> => {
      try {
        const next = await loadStepUp();

        if (live) {
          setLoaded(next);
        }
      } catch {
        // The code field stays disabled; a reload tries again.
      }
    };

    void run();

    return () => {
      live = false;
    };
  }, []);

  return (
    <Card>
      <CardHeader className="text-center">
        <CardTitle>{t("Two-factor authentication")}</CardTitle>
        <CardDescription>
          {t("Enter the code from your authenticator app.")}
        </CardDescription>
      </CardHeader>
      <CardContent>
        {loaded ? <loaded.StepUpForm client={loaded.client} /> : <CodeForm />}
      </CardContent>
    </Card>
  );
}
