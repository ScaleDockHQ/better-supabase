import type { Result } from "better-supabase";

import { dbError, err, fromProblem, isProblem, ok } from "better-supabase";
import * as v from "valibot";

import { bsb, supabase } from "./supabase/client.native";

const CheckoutStarted = v.object({ url: v.optional(v.string()) });

export interface PlanOption {
  readonly key: string;
  readonly name: string;
  readonly priceCents: number;
}

/**
 * The fixture's plan catalog (`public.plans`, readable by every signed-in user)
 * and the organization's plan, through PostgREST as the caller.
 */
export async function loadPlanCatalog(
  organizationId: string,
): Promise<{
  readonly plans: readonly PlanOption[];
  readonly current: string | undefined;
}> {
  const [plans, subscription] = await Promise.all([
    bsb.db.plans
      .list({
        select: ["key", "name", "price_cents"],
        orderBy: { position: "asc" },
      })
      .orThrow(),
    bsb.db.subscriptions
      .get(
        { where: { organization_id: organizationId } },
        { select: ["plan_key"], optional: true },
      )
      .orThrow(),
  ]);

  return {
    plans: plans.map((plan) => ({
      key: plan.key,
      name: plan.name,
      priceCents: Number(plan.price_cents),
    })),
    current: subscription?.plan_key ?? undefined,
  };
}

/**
 * Starts Checkout through the app's own API route (`app/api/checkout+api.ts`),
 * which holds the Stripe key, with the caller's access token. In development
 * Expo resolves the relative URL against the dev server.
 */
export async function startCheckout(
  plan: string,
): Promise<Result<{ readonly url: string | undefined }>> {
  const { data } = await supabase.auth.getSession();

  const response = await fetch("/api/checkout", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${data.session?.access_token ?? ""}`,
    },
    body: JSON.stringify({ plan }),
  });

  if (!response.ok) {
    const problem: unknown = await response.json().catch(() => undefined);

    return err(
      isProblem(problem)
        ? fromProblem(problem)
        : dbError("unexpected", `Checkout answered ${response.status}`),
    );
  }

  const started = v.safeParse(
    CheckoutStarted,
    await response.json().catch(() => undefined),
  );

  if (!started.success) {
    return err(dbError("unexpected", "Checkout answered without a session"));
  }

  return ok({ url: started.output.url });
}
