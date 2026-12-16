import { rpcTransport } from "better-supabase/blocks";
import {
  agentSignatureResponse,
  createAgentCheckout,
  verifyAgentSignature,
} from "better-supabase/blocks/agent-checkout";
import * as v from "valibot";

import { agentSignatures } from "@/features/checkout-sessions/agent-requests";
import { blockConfig } from "@/lib/supabase/blocks.config";
import { bsbCore as bsb } from "@/lib/supabase/server-core";

const Body = v.object({
  cartId: v.pipe(v.string(), v.uuid()),
  protocol: v.picklist(["acp", "ucp"]),
});

const API_SCHEMA = blockConfig["agent-checkout"].api;

/**
 * `POST /api/agent-checkout/sessions`: a shopping agent opens a checkout
 * session. The bearer token says for whom it acts and what it may do; the
 * signature (Web Bot Auth) says which agent it is. The second never replaces
 * the first.
 */
export const POST = bsb.route(
  async (request, { db, tenant }) => {
    const signatures = agentSignatures();

    if (!signatures) {
      return new Response(null, { status: 503 });
    }

    const agent = await verifyAgentSignature(request, signatures);

    if (!agent.ok) {
      return agentSignatureResponse(agent.error);
    }

    const idempotencyKey = request.headers.get("idempotency-key");
    const body: unknown = await request.json();
    const parsed = v.safeParse(Body, body);

    if (!parsed.success || idempotencyKey === null) {
      return new Response(null, { status: 400 });
    }

    const checkout = createAgentCheckout({
      transport: rpcTransport(db.$client, { schema: API_SCHEMA }),
      tenant,
      agent: agent.data,
      requireSignedAgent: true,
    });

    return checkout.createSession({ ...parsed.output, idempotencyKey, body });
  },
  { requireTenant: true },
);
