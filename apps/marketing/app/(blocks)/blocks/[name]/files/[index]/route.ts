import type { MigrationFileBody } from "@/lib/migration-file";

import { highlight } from "@/components/code-block";
import { blockMigrations } from "@/lib/block-migrations";
import { getBlock } from "@/lib/blocks";
import { HIGHLIGHT_LIMIT, plainHtml } from "@/lib/migration-file";

/** One migration file of a block, highlighted, for the viewer's other files. */
export async function GET(
  _request: Request,
  { params }: { params: Promise<{ name: string; index: string }> },
): Promise<Response> {
  const { name, index } = await params;
  const block = getBlock(name);
  const position = /^\d+$/u.test(index) ? Number(index) : -1;
  const file = block ? blockMigrations(name).files.at(position) : undefined;

  if (file === undefined || position < 0) {
    return new Response("Not found\n", { status: 404 });
  }

  const body: MigrationFileBody = {
    contents: file.contents,
    html:
      file.contents.length > HIGHLIGHT_LIMIT
        ? plainHtml(file.contents)
        : await highlight(file.contents, "sql"),
  };

  return Response.json(body, {
    headers: { "Cache-Control": "public, max-age=3600, s-maxage=86400" },
  });
}
