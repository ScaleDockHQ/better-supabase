import "server-only";
import { forwardBlockEvents } from "better-supabase/events";
import { createOnRequestError } from "better-supabase/next/instrumentation";
import { registerWorkflowLifecycle } from "better-supabase/workflow-sdk";

import { betterSupabase } from "@/lib/supabase";
import { bsb } from "@/lib/supabase/server";

let onRequestError: ReturnType<typeof createOnRequestError> | undefined;

/**
 * The handler behind `onRequestError` in `instrumentation.ts`. The first call
 * also starts forwarding `request.failed` to a structured log line, which a log
 * drain picks up; swap the sink for a queue or an incident tool.
 */
export function requestErrorHandler(): ReturnType<typeof createOnRequestError> {
  if (!onRequestError) {
    forwardBlockEvents(
      betterSupabase,
      {
        send: (events) => {
          for (const event of events) {
            console.error(JSON.stringify(event));
          }
        },
      },
      {
        source: "https://example.bettersupabase.com",
        types: ["request.failed"],
      },
    );
    onRequestError = createOnRequestError(betterSupabase);
  }

  return onRequestError;
}

/**
 * Writes every workflow run that completes or fails on this server to the
 * outbox as `workflow_sdk.run_completed` and `workflow_sdk.run_failed`. Without
 * `WORKFLOW_TARGET_WORLD` the app runs on the Vercel World, which has no
 * trigger that copies runs into `workflow_runs`, so the hooks record the end
 * states there too. Returns the function that unregisters the hooks.
 */
export function registerWorkflowReports(): () => void {
  const admin = bsb.admin();

  const options: Parameters<typeof registerWorkflowLifecycle>[0] = {
    outbox: admin.outbox,
    events: betterSupabase.events,
  };

  if (process.env["WORKFLOW_TARGET_WORLD"] === undefined) {
    return registerWorkflowLifecycle({
      ...options,
      runs: admin.workflows.runs,
    });
  }

  return registerWorkflowLifecycle(options);
}
