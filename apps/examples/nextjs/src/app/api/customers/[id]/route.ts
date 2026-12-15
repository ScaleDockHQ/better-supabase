import { dbError, isDbError } from "better-supabase";
import * as v from "valibot";

import { bsbCore as bsb } from "../../../../lib/supabase/server-core";

export const GET = bsb.route<{ id: string }>((_request, { db, params }) =>
  db.customers.get(params.id, {
    select: ["id", "name", "status", "organizationId"],
  }),
);

/** Deleting needs a second factor verified in this session. */
export const DELETE = bsb.route<{ id: string }>(
  (_request, { db, params }) => db.customers.delete(params.id),
  { aal: "aal2" },
);

/**
 * Renames a customer. The params and body are validated before the handler runs
 * (a bad id or name answers 422 with every issue), the repository comes from
 * `services`, and `problem` gives a missing row the app's own code.
 */
export const PATCH = bsb.route(
  {
    input: {
      params: v.object({ id: v.pipe(v.string(), v.uuid()) }),
      body: v.object({
        name: v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(200)),
      }),
    },
    services: ({ db }) => ({ customers: db.customers }),
    problem: (error) =>
      isDbError(error) && error.kind === "not_found"
        ? dbError("not_found", "No such customer", {
            code: "CUSTOMER_NOT_FOUND",
          })
        : undefined,
  },
  ({ params, body, services }) =>
    services.customers.update(
      params.id,
      { name: body.name },
      { select: ["id", "name", "status"] },
    ),
);
