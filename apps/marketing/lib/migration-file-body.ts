import type { MigrationFileBody } from "@/lib/migration-file";

import { highlight } from "@/components/code-block";
import { HIGHLIGHT_LIMIT, plainHtml } from "@/lib/migration-file";

export async function migrationFileBody(
  contents: string,
): Promise<MigrationFileBody> {
  return {
    contents,
    html:
      contents.length > HIGHLIGHT_LIMIT
        ? plainHtml(contents)
        : await highlight(contents, "sql"),
  };
}
