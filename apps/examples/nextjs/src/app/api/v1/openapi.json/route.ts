import { createOpenApi } from "better-supabase/spec";

import { API_BASE_PATH, apiResources } from "@/features/api/api-resources";
import { getTables } from "@/features/api/load-tables";
import { betterSupabaseApi } from "@/lib/supabase/api";
import { bsbApi } from "@/lib/supabase/server-api";

// Creating the API server installs the connection runtime (ADR 0635) that
// `loadTables` needs. The call keeps that import: no request uses the server,
// and without it the build passes only when another route in the same worker
// has installed the runtime.
void Reflect.has(bsbApi, "installed");

await getTables(betterSupabaseApi, Object.keys(apiResources));

const document = createOpenApi(betterSupabaseApi, {
  info: { title: "Example SaaS API", version: "1.0.0" },
  basePath: API_BASE_PATH,
  resources: apiResources,
  blocks: false,
});

export function GET(): Response {
  return Response.json(document);
}
