---
"better-supabase": minor
---

`db.advisories.importSbom({ versionId, bom, format: "spdx-3.0" })` imports an SPDX 3.0 JSON-LD document next to CycloneDX. Every package becomes a component with its package URL, CPE, supplier, hashes and licenses. `parseSpdx` reads a document without storing it. SPDX 2.x and 3.1 documents are refused, and so is a package with more than 200 licenses.
