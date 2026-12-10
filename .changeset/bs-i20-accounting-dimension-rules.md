---
"better-supabase": minor
---

The `accounting` block adds dimension hierarchies, defaults, rules and allocations. `setDimensionValueParent` builds a hierarchy and a report filter `{ location: { rollup: "NL" } }` includes the values below `NL`. `saveDimensionDefault` fills the dimensions a line omits from an account, a party or another value. `saveDimensionRule` requires, fixes or forbids a dimension on an account or account type, and `saveDimensionBlock` blocks a pair of values, both checked when an entry posts. `saveAllocationRule` and `runAllocation` spread a cost over the values of a dimension by weight, once per period.
