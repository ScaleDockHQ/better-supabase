// Written by `better-supabase gen api` for the OpenAPI document. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:d97760797bb6329d9ec1f2158728178fa3af9f267d4491cc5a9c043b188221b1

import { entityApiDocument } from "../../../lib/supabase/api/openapi";

/** `GET /api/openapi.json`: the document of the generated routes. */
export function GET(): Response {
  return Response.json(entityApiDocument);
}
