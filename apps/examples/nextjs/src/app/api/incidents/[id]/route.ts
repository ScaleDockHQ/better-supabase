// Written by `better-supabase gen api` for incidents.incident. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:75e71b97d4b1e719e5c6c6f71dbcf5821b73b193820315cea99fe1d7bf1b7d47

import { validate } from "better-supabase";
import { entityWireSchema } from "better-supabase/blocks";
import { incidentChangesSchema } from "better-supabase/blocks/incidents";

import { bsb } from "@/lib/supabase/server";

const change = entityWireSchema(incidentChangesSchema);

/** `GET /api/incidents/{id}`: one `incidents.incident` the caller can read. */
export const GET = bsb.route<{ id: string }>((_request, { db, params }) => {
  const { id } = params;

  return db.incidents.getIncident(id);
});

/** `PATCH /api/incidents/{id}`: changes the keys the JSON body sets. */
export const PATCH = bsb.route<{ id: string }>(
  async (request, { db, params }) => {
    const { id } = params;

    const json: unknown = await request.json().catch(() => undefined);
    const body = await validate(change, json, "incident");

    if (!body.ok) {
      return body;
    }

    return db.incidents.update({ incidentId: id, changes: body.data });
  },
);
