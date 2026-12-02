"use client";

import type { ReactNode } from "react";

import { useAuthRouter } from "better-supabase/next/client";
import { OfflineBoundary } from "better-supabase/next/offline";
import { useLocale } from "next-intl";
import { useRouter } from "next/navigation";

import { localizedPath } from "@/i18n/routing";
import { bsb } from "@/lib/supabase/client";

/**
 * Keeps the signed-in shell in step with the session and the network
 * (better-supabase 0.95). `useAuthRouter` loads the sign-in page as a full
 * document when the session ends or another user signs in, in any tab; sign-ins
 * and claim changes stay with `useSessionChange`. `OfflineBoundary` hands
 * `useOffline()` to the data hooks and pauses token refreshes and the Realtime
 * socket while offline, then refreshes the router once on reconnect. The static
 * shell renders it, so the first settled session is the baseline.
 */
export function SessionBridge({ children }: { children: ReactNode }) {
  const locale = useLocale();
  const router = useRouter();

  useAuthRouter(bsb.auth, {
    onChange: (event) => {
      if (event.change === "signed_out" || event.change === "user_changed") {
        window.location.assign(localizedPath(locale, "/login"));
      }
    },
  });

  return (
    <OfflineBoundary
      client={bsb.supabase}
      onOnline={() => {
        router.refresh();
      }}
    >
      {children}
    </OfflineBoundary>
  );
}
