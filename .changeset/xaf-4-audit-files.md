---
"better-supabase": minor
---

**Breaking:** `xafAdapter()` writes the Dutch audit file XAF 4.0 by default and reads both 4.0 and 3.2. The Dutch tax authority takes only 4.0 from 1 January 2027. A 4.0 export needs `company.country` and `company.taxId`; without them it throws an `AuditFileError` with code `AUDIT_FILE_INVALID`. To keep writing the old file, pass `xafAdapter({ version: "3.2" })`.

The export takes an RGS release in `rgsVersion` and the RGS codes from the accounting block, and an import that meets RGS codes warns with `AUDIT_RGS_NOT_IMPORTED`. New exports: `XAF_4_NAMESPACE` and `XafVersion`.
