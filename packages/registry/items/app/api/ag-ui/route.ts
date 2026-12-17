import { dbError, err } from "better-supabase";
import { createAgUiHandler } from "better-supabase/ai-sdk/protocols";

import { assistant, assistantContext } from "@/lib/assistant";
import { bsb } from "@/lib/supabase/server";

/** `POST /api/ag-ui`: the same assistant for an AG-UI front end. */
export const POST = bsb.route(
  (request, { session, tenant, supabase }) =>
    session.kind === "user"
      ? createAgUiHandler({
          assistant: assistant(),
          resolve: () => ({
            session,
            context: assistantContext(supabase, session.user.id, tenant),
          }),
        })(request)
      : err(dbError("unauthorized", "Sign in to use the assistant")),
  { requireTenant: true },
);
