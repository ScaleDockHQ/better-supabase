import * as v from "valibot";

/**
 * Above this many characters a file is shown plain, because Shiki's markup is
 * about ten times the source.
 */
export const HIGHLIGHT_LIMIT = 100_000;

export const migrationFileBodySchema = v.object({
  contents: v.string(),
  html: v.string(),
});

export type MigrationFileBody = v.InferOutput<typeof migrationFileBodySchema>;

export function plainHtml(contents: string): string {
  const escaped = contents
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");

  return `<pre class="shiki"><code>${escaped}</code></pre>`;
}
