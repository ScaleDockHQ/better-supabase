// Written by `better-supabase gen api` for incidents.incident. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:d6ef218d17badc10e4511a0f13d398938760e0c799b5c60940c476823d8cec82

import { dbError, err, validate } from "better-supabase";
import { entityWireSchema } from "better-supabase/blocks";
import { incidentInputSchema } from "better-supabase/blocks/incidents";

import { bsb } from "@/lib/supabase/server";

import { incidentsList } from "../../../lib/supabase/api/incidents.list";

const input = entityWireSchema(incidentInputSchema);

/**
 * `GET /api/incidents`: one keyset page of `incidents.incident` as the caller,
 * with `q`, `sort`, `limit`, `after` and one parameter per filter.
 */
export const GET = bsb.route(
  (request, { db, tenant }) => {
    const query = incidentsList.parse(request.nextUrl.searchParams);

    if (!query.ok) {
      return err(
        dbError("validation", "Invalid list query", { issues: query.issues }),
      );
    }

    return db.incidents.page({ ...query.value, organizationId: tenant });
  },
  { requireTenant: true },
);

/** `POST /api/incidents`: creates a `incidents.incident` from the JSON body. */
export const POST = bsb.route(
  async (request, { db, tenant }) => {
    const json: unknown = await request.json().catch(() => undefined);
    const body = await validate(input, json, "incident");

    if (!body.ok) {
      return body;
    }

    return db.incidents.open({ organizationId: tenant, input: body.data });
  },
  { requireTenant: true },
);
