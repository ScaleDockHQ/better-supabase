---
"better-supabase": minor
---

The consents block reads the Disclosed Vendors segment of an IAB TCF string, which TCF 2.3 made mandatory, and keeps it in the parsed signal as `disclosedVendors`: a list of `[first, last]` vendor id ranges, or `null` for a string without the segment. Run `better-supabase upgrade` and create a migration to replace `parse_tc_string`. Signals recorded earlier keep what was parsed then.
