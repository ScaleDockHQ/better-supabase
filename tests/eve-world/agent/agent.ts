import { defineAgent } from "eve";

import { scriptedModel } from "./model.ts";

const retention = process.env["EVE_WORLD_RETENTION"];
const idleMs = Number(process.env["EVE_WORLD_IDLE_MS"] ?? 0);

export default defineAgent({
  model: scriptedModel,
  // eve has no Gateway catalog entry for a scripted model.
  modelContextWindowTokens: 200_000,
  experimental: {
    workflow: {
      // The server reads the delivery mode and the connection from the environment.
      // EVE_WORLD_LOCAL=1 runs eve's own file World, the reference the scenarios compare against.
      ...(process.env["EVE_WORLD_LOCAL"] === "1"
        ? {}
        : { world: "better-supabase/workflow-sdk/world" }),
      // Without telemetry that records inputs and outputs, eve 1.18 gives a session
      // retention 0, so a built server deletes its history the moment it ends. The
      // scenarios read that history after a session ends, so they keep it unless a test
      // asks for 0.
      ...(retention === "0"
        ? { retention: 0 }
        : { retention: "default" as const }),
    },
  },
  ...(idleMs > 0 ? { limits: { sessionTimeoutMs: idleMs } } : {}),
});
