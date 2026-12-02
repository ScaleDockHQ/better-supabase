"use client";

import { KITCHEN_EVENT } from "better-supabase/blocks/orders";
import { useBroadcast } from "better-supabase/react";
import { defineTopic } from "better-supabase/realtime";

import { useRouter } from "@/i18n/navigation";

// The orders block's trigger sends with `realtime.send`, so Realtime stores each
// broadcast and can replay the ones a display missed while it was offline.
const kitchen = defineTopic("kitchen:{organizationId}", { replay: true });

/**
 * Refreshes the page when a line changes state anywhere in the organization's
 * kitchen. The orders block broadcasts on the private `kitchen:<org>` topic,
 * which members with `orders.read` or `orders.prepare` can receive. After a
 * rejoin, replayed broadcasts refresh the page like live ones, and `onResync`
 * refreshes it once when the replay can't cover the gap (better-supabase
 * 0.95).
 */
export function KitchenLive({ organizationId }: { organizationId: string }) {
  const router = useRouter();

  useBroadcast(
    kitchen,
    { organizationId },
    {
      [KITCHEN_EVENT]: () => {
        router.refresh();
      },
    },
    {
      onResync: () => {
        router.refresh();
      },
    },
  );

  return null;
}
