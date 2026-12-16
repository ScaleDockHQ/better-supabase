import { ok } from "better-supabase";
import * as v from "valibot";

import { bsb } from "@/lib/supabase/server";

const Query = v.object({
  versionId: v.pipe(v.string(), v.uuid()),
  format: v.optional(v.picklist(["cyclonedx", "spdx-3.0"]), "cyclonedx"),
});

/**
 * `POST /api/advisories/sbom?versionId=...&format=spdx-3.0`: the release job
 * uploads the SBOM it built for a product version.
 */
export const POST = bsb.route(
  async (request, { db }) => {
    const { searchParams } = new URL(request.url);
    const query = v.safeParse(Query, Object.fromEntries(searchParams));

    if (!query.success) {
      return new Response(null, { status: 400 });
    }

    const imported = await db.advisories.importSbom({
      ...query.output,
      bom: await request.text(),
    });

    return imported.ok
      ? ok({ components: imported.data.sbomComponents })
      : imported;
  },
  { requireTenant: true, permission: "advisories.write" },
);
