import { toStandardJsonSchema } from "@valibot/to-json-schema";
import {
  approvalPolicy,
  strictestApproval,
  supabaseTool,
} from "better-supabase/eve";
import { defineTool } from "eve/tools";
import * as v from "valibot";

import { bsb } from "../lib/server";

// The note is written as the member who asked, so the fixture's tenant policy
// on `public.notes` decides where it may go. The token carries the agent's
// `act` claim and no permission keys. Each call waits for a member to approve
// it in the approvals block, under
// `blocks.approvals.options.policies.eve_tool_call.add_note`. A note that
// mentions a password is refused before anyone is asked: `strictestApproval`
// keeps the stricter of the two policies.
export default defineTool(
  supabaseTool({
    server: bsb,
    agent: "assistant",
    // Agents are read-only by default; this tool writes as the user.
    readOnly: false,
    description: "Adds a note to one of the organization's customers",
    // eve sends the model the JSON Schema of the input.
    inputSchema: toStandardJsonSchema(
      v.object({
        customerId: v.pipe(v.string(), v.uuid()),
        body: v.pipe(v.string(), v.minLength(1), v.maxLength(4000)),
      }),
    ),
    permission: "notes.write",
    approval: strictestApproval(
      approvalPolicy({ server: bsb, agent: "assistant" }),
      ({ toolInput }) =>
        JSON.stringify(toolInput).includes("password")
          ? { type: "denied", reason: "Notes must not hold passwords." }
          : "not-applicable",
    ),
    async execute({ customerId, body }, { db, context }) {
      const note = await db.notes
        .create({ customerId, body, organizationId: context.tenant ?? "" })
        .orThrow();

      return { id: note.id };
    },
  }),
);
