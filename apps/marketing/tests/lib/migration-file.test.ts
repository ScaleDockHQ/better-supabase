import { describe, expect, it } from "vitest";

import { HIGHLIGHT_LIMIT, plainHtml } from "../../lib/migration-file";

describe("migration file markup", () => {
  it("escapes SQL in the plain form", () => {
    expect(plainHtml("select 1 < 2 & 3 > 2")).toBe(
      '<pre class="shiki"><code>select 1 &lt; 2 &amp; 3 &gt; 2</code></pre>',
    );
  });

  it("keeps the highlight limit well under the response size cap", () => {
    expect(HIGHLIGHT_LIMIT * 12).toBeLessThan(4_500_000);
  });
});
