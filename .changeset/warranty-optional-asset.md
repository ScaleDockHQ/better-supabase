---
"better-supabase": minor
---

A warranty claim no longer needs an asset, so a part or purchase that is not an asset can be claimed. `createClaim` takes `assetId` as optional, and a claim and the `warranty_claim.*` events now read `assetId: string | null`. Code that reads `claim.assetId` as a string must handle `null`. `better-supabase upgrade` moves an installed `warranty` block to version 2, which drops `not null` from the claim's asset column; stored claims keep their asset.

| Before                                   | After                                            |
| ---------------------------------------- | ------------------------------------------------ |
| `WarrantyClaimInput.assetId: string`     | `WarrantyClaimInput.assetId?: string`            |
| `WarrantyClaim.assetId: string`          | `WarrantyClaim.assetId: string \| null`          |
| `WarrantyClaimEventData.assetId: string` | `WarrantyClaimEventData.assetId: string \| null` |
