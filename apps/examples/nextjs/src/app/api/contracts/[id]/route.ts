// Written by `better-supabase gen api` for contracts.contract. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:8419d96bce30bb36f4a94cb063a64086759d0f8c84f543fb489d64202eda3f32

import { validate } from "better-supabase";
import { entityWireSchema } from "better-supabase/blocks";
import { contractChangesSchema } from "better-supabase/blocks/contracts";

import { bsb } from "@/lib/supabase/server";

const change = entityWireSchema(contractChangesSchema);

/** `GET /api/contracts/{id}`: one `contracts.contract` the caller can read. */
export const GET = bsb.route<{ id: string }>((_request, { db, params }) => {
  const { id } = params;

  return db.contracts.get(id);
});

/** `PATCH /api/contracts/{id}`: changes the keys the JSON body sets. */
export const PATCH = bsb.route<{ id: string }>(
  async (request, { db, params }) => {
    const { id } = params;

    const json: unknown = await request.json().catch(() => undefined);
    const body = await validate(change, json, "contract");

    if (!body.ok) {
      return body;
    }

    return db.contracts.update({ contractId: id, changes: body.data });
  },
);
