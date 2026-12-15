import { apiCatalog, apiCatalogResponse } from "better-supabase/spec";

import { API_BASE_PATH } from "@/features/api/api-resources";
import { entityApiDocument } from "@/lib/supabase/api/openapi";

/**
 * The app's public APIs as an RFC 9727 catalog: the generated entity API and
 * the resources under `/api/v1`. `HEAD` uses this handler too.
 */
export async function GET(request: Request): Promise<Response> {
  const catalog = apiCatalog({
    origin: new URL(request.url).origin,
    apis: [
      {
        document: entityApiDocument,
        documentUrl: "/api/openapi.json",
        url: "/api",
      },
      {
        document: { info: { title: "Example SaaS API" } },
        documentUrl: `${API_BASE_PATH}/openapi.json`,
        url: API_BASE_PATH,
      },
    ],
  });

  return apiCatalogResponse(catalog, request);
}
