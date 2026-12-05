import { env } from "@/env";
import { durableCacheRead, publicRead, remoteRead } from "@/lib/durable-probe";
import { computedEnvRead } from "@/lib/durable-probe-computed";
import { processId } from "@/lib/durable-probe-process";
import { staticRead } from "@/lib/durable-probe-static";

/**
 * Reads four `"use cache: remote"` entries (two through better-supabase, one
 * with a literal env read and one with a computed env read) and one
 * `bsb.durableCached()` entry for tests/next-durable-cache, and says which
 * process filled each. Needs `Authorization: Bearer $BSB_TAG_PROBE_SECRET`;
 * without the key, or with one shorter than 32 characters, the route does not
 * exist.
 */
export async function GET(request: Request): Promise<Response> {
  const secret = env.BSB_TAG_PROBE_SECRET;

  if (!secret || secret.length < 32) {
    return new Response(null, { status: 404 });
  }

  if (request.headers.get("authorization") !== `Bearer ${secret}`) {
    return new Response(null, { status: 401 });
  }

  const [publicFill, remoteFill, durableCacheFill, staticFill, computedFill] =
    await Promise.all([
      publicRead(),
      remoteRead(),
      durableCacheRead(),
      staticRead(),
      computedEnvRead(),
    ]);

  return Response.json(
    {
      process: processId(),
      public: publicFill,
      remote: remoteFill,
      kept: durableCacheFill,
      static: staticFill,
      computed: computedFill,
    },
    { headers: { "cache-control": "no-store" } },
  );
}
