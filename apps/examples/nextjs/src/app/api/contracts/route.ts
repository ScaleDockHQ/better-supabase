// Written by `better-supabase gen api` for contracts.contract. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:6685ffa6f211f9d7f60d1c8a762a5cda8ee6f9c8e24743b086b1f7a13707fe58

import { dbError, err, validate } from "better-supabase";
import { entityWireSchema } from "better-supabase/blocks";
import { contractInputSchema } from "better-supabase/blocks/contracts";

import { bsb } from "@/lib/supabase/server";

import { contractsList } from "../../../lib/supabase/api/contracts.list";

const input = entityWireSchema(contractInputSchema);

/**
 * `GET /api/contracts`: one keyset page of `contracts.contract` as the caller,
 * with `q`, `sort`, `limit`, `after` and one parameter per filter.
 */
export const GET = bsb.route(
  (request, { db, tenant }) => {
    const query = contractsList.parse(request.nextUrl.searchParams);

    if (!query.ok) {
      return err(
        dbError("validation", "Invalid list query", { issues: query.issues }),
      );
    }

    return db.contracts.page({ ...query.value, organizationId: tenant });
  },
  { requireTenant: true },
);

/** `POST /api/contracts`: creates a `contracts.contract` from the JSON body. */
export const POST = bsb.route(
  async (request, { db, tenant }) => {
    const json: unknown = await request.json().catch(() => undefined);
    const body = await validate(input, json, "contract");

    if (!body.ok) {
      return body;
    }

    return db.contracts.create({ organizationId: tenant, input: body.data });
  },
  { requireTenant: true },
);
