# Vendored schemas

These are the official, unmodified schemas (plus one upstream migration and the SCIM RFCs, whose schemas are JSON inside the RFC text) the
standards suite validates output against. The formatter skips this folder, so each file keeps the
upstream bytes and `tests/standards/sources.test.ts` checks the SHA-256 below.
To move a pin, download the new file from its source, update this table and
the matching `SPEC_PINS` entry in one change.

| File | Version | Source | SHA-256 |
|---|---|---|---|
| `openapi-3.0.json` | OpenAPI 3.0, schema 2024-10-18 | https://spec.openapis.org/oas/3.0/schema/2024-10-18 | `2385f5bbb8c37878daae73baeabe7f34b2f022a4a8c049329ee61f71796f039c` |
| `openapi-3.1.json` | OpenAPI 3.1, schema 2026-08-03 | https://spec.openapis.org/oas/3.1/schema/2026-08-03 | `59f106413cb48c31299f96f024c938d3628aed6cd02cd14bcfb2fcaae7a130b6` |
| `openapi-3.2.json` | OpenAPI 3.2, schema 2026-08-30 | https://spec.openapis.org/oas/3.2/schema/2026-08-30 | `ec53db6e114b768ff2d273b232bda210f51b70c5e57d57ac8daf7e8496a6e073` |
| `overlay-1.0.json` | Overlay 1.0, schema 2026-04-01 | https://spec.openapis.org/overlay/1.0/schema/2026-04-01 | `78973008684ac8bab89321cf984cbd7682fc4702ff08a05ffa13db1ed9667d3d` |
| `overlay-1.1.json` | Overlay 1.1, schema 2026-04-01 | https://spec.openapis.org/overlay/1.1/schema/2026-04-01 | `f60356aef05d0f2dd0ca7ee7ecbe4d824938cc64ebf5c1b6793bbdb687808d13` |
| `overlay-1.2.json` | Overlay 1.2, schema 2026-08-08 | https://spec.openapis.org/overlay/1.2/schema/2026-08-08 | `4ace4f0fb3e797c5fec7669100e969cd7c187981cc98235ad6a4c5a590e655dd` |
| `arazzo-1.0.json` | Arazzo 1.0, schema 2025-10-15 | https://spec.openapis.org/arazzo/1.0/schema/2025-10-15 | `b8715bd824fffcb2accf5077977d37c9e7a15be60d785e7a3a51cf600fd46ad4` |
| `arazzo-1.1.json` | Arazzo 1.1, schema 2026-04-15 | https://spec.openapis.org/arazzo/1.1/schema/2026-04-15 | `37be908409bdb2f7bffe61fa23685c7e84cbeebfafac475a1d01dbc50ff7ab9e` |
| `asyncapi-3.0.0.json` | AsyncAPI 3.0.0, spec-json-schemas v6.11.1 | https://raw.githubusercontent.com/asyncapi/spec-json-schemas/v6.11.1/schemas/3.0.0.json | `d4571a420e6ffb7fcc7066c95a6db1202f299a3c51daa103d0706bf30f95e626` |
| `asyncapi-3.1.0.json` | AsyncAPI 3.1.0, spec-json-schemas v6.11.1 | https://raw.githubusercontent.com/asyncapi/spec-json-schemas/v6.11.1/schemas/3.1.0.json | `51d3274899ad2875f25c18fd1aef4d5512f0a97be785d519740bde55a4162f61` |
| `sarif-2.1.0.json` | SARIF 2.1.0 errata 01 | https://docs.oasis-open.org/sarif/sarif/v2.1.0/errata01/os/schemas/sarif-schema-2.1.0.json | `c3b4bb2d6093897483348925aaa73af03b3e3f4bd4ca38cef26dcb4212a2682e` |
| `cloudevents-1.0.2.json` | CloudEvents 1.0.2 JSON format | https://raw.githubusercontent.com/cloudevents/spec/v1.0.2/cloudevents/formats/cloudevents.json | `e28a6d252d7b7238d176618f6bbf6cde570b26a867bc5241563aed34c9dd1d83` |
| `mcp-2026-07-28.json` | MCP 2026-07-28 | https://raw.githubusercontent.com/modelcontextprotocol/modelcontextprotocol/main/schema/2026-07-28/schema.json | `ef70b61f99b6d2e5e3b46863822eab08dff6a45bedc7a08914e0e5b133f40203` |
| `mcp-2025-11-25.json` | MCP 2025-11-25 | https://raw.githubusercontent.com/modelcontextprotocol/modelcontextprotocol/main/schema/2025-11-25/schema.json | `268a5f82ba70fd7e4b6dc4aa1e64f116f74b4d0edcb69dc046829c79dd4e97e7` |
| `mcp-2025-06-18.json` | MCP 2025-06-18 | https://raw.githubusercontent.com/modelcontextprotocol/modelcontextprotocol/main/schema/2025-06-18/schema.json | `af845e7e5b9d27107d1690f0936022546177a1403e63ffb11470135b296a2e01` |
| `mcp-2025-03-26.json` | MCP 2025-03-26 | https://raw.githubusercontent.com/modelcontextprotocol/modelcontextprotocol/main/schema/2025-03-26/schema.json | `e720669548c8100a4282c49e580efd6ddf7f28899ea786fc8db251dbdb356131` |
| `mcp-registry-server-2025-12-11.json` | MCP Registry `server.json` 2025-12-11 | https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json | `3fba09590c99f61735d234822279f4223fab9e300c0a81e81c91ab62a4114de0` |
| `stripe-sync-engine-1.0.32-bootstrap.sql` | Stripe Sync Engine 1.0.32 (`@stripe/sync-engine`), `dist/migrations/0000_initial_migration.sql` of the npm release (the release has no git tag). The engine makes the `stripe` object tables at run time from Stripe's OpenAPI spec, so no file holds them; `sql-modules-standards.test.ts` lists the columns 1.0.32 always adds to `stripe.active_entitlements` | https://unpkg.com/@stripe/sync-engine@1.0.32/dist/migrations/0000_initial_migration.sql | `2ed270c8d63e94c4a0da7e1280cb3c9c770bcb45794a68603bad0f880daebb65` |
| `rfc7643.txt` | RFC 7643, SCIM Core Schema | https://www.rfc-editor.org/rfc/rfc7643.txt | `df799c112a3fa5be3c0fe054c08b1f4eb5d07590c4c8343a014c4537bf638ae3` |
| `rfc7644.txt` | RFC 7644, SCIM Protocol | https://www.rfc-editor.org/rfc/rfc7644.txt | `b9078e016c98b86934a23c80926b74fc8b59885ab2943729ec2493c17488a09b` |
| `iso-4217-list-one-2026-09-17.xml` | ISO 4217 List One, published 2026-09-17 (SIX, the maintenance agency) | https://www.six-group.com/dam/download/financial-information/data-center/iso-currrency/lists/list-one.xml | `33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff` |
| `xaf-4.0.xsd` | Auditfile Financieel (XAF) 4.0, `XmlAuditfileFinancieel4.0.xsd` of release 4.0.3 (Belastingdienst) | https://odb.belastingdienst.nl/wp-content/uploads/2025/04/XMLAuditfile-Financieel-XAF-v-4.0.3.zip | `a6f35d4639deb3c4a4dc1b060cbf946558c8d3291a84ff6a75de2a0f6590dd82` |
| `xaf-4.0-test.xml` | The test file of the same release, `XAF_4_0_Test_100425.XAF` | https://odb.belastingdienst.nl/wp-content/uploads/2025/04/XMLAuditfile-Financieel-XAF-v-4.0.3.zip | `e2feffd3f10c6209e8285d5a0cb3d0af73143857e8b61dbe62548c4a604cec11` |
| `shadcn-registry-4.24.1.json` | shadcn registry schema, release `shadcn@4.24.1` (commit `a3ba5d4`) | https://raw.githubusercontent.com/shadcn-ui/ui/a3ba5d44947e53034ac124f728e20b3b5b20e53f/apps/v4/public/schema/registry.json | `e716ebe595bbc189db2627cb75f0484cd765a09eb397a89b1f1c49074220d4bb` |
| `shadcn-registry-item-4.24.1.json` | shadcn registry item schema, release `shadcn@4.24.1` (commit `a3ba5d4`) | https://raw.githubusercontent.com/shadcn-ui/ui/a3ba5d44947e53034ac124f728e20b3b5b20e53f/apps/v4/public/schema/registry-item.json | `cdf0fba75a26ebf594018264eff2d55407ec14deb3071d0fce0e2b20848e5d44` |
| `xrechnung-3.0.2-01.01a-ubl.xml` | XRechnung 3.0.2 test suite 2026-08-31 (KoSIT, Apache-2.0), `instances/standard/01.01a-INVOICE_ubl.xml` | https://github.com/itplr-kosit/xrechnung-testsuite/releases/download/v2026-08-31/xrechnung-3.0.2-testsuite-2026-08-31.zip | `0efafa05c74d06ff25bbc2b70bcb2e9f14b97d22a4b33c5e92838bf2cc8986cb` |
| `xrechnung-3.0.2-01.10a-ubl.xml` | XRechnung 3.0.2 test suite 2026-08-31 (KoSIT, Apache-2.0), `instances/standard/01.10a-INVOICE_ubl.xml` | https://github.com/itplr-kosit/xrechnung-testsuite/releases/download/v2026-08-31/xrechnung-3.0.2-testsuite-2026-08-31.zip | `46623267fb5ac5a0c8a46718e7f27f310b4ea4aed6c7843bafcb57336b5de425` |
| `gen-ai-input-messages.json` | OpenTelemetry GenAI conventions 0.1.0, `gen_ai.input.messages` (Apache-2.0) | https://raw.githubusercontent.com/open-telemetry/semantic-conventions-genai/v0.1.0/model/gen-ai/gen-ai-input-messages.json | `a9f0788ddeaa8853106d4ac353aa09d96abd7002da74673e2b63ea16efa53cdc` |
| `gen-ai-output-messages.json` | OpenTelemetry GenAI conventions 0.1.0, `gen_ai.output.messages` (Apache-2.0) | https://raw.githubusercontent.com/open-telemetry/semantic-conventions-genai/v0.1.0/model/gen-ai/gen-ai-output-messages.json | `01daaafa9d7fd06e1f532ee4f50e4b9d3b4f9b9145d195018dbd6273006bfad7` |
| `gen-ai-system-instructions.json` | OpenTelemetry GenAI conventions 0.1.0, `gen_ai.system_instructions` (Apache-2.0) | https://raw.githubusercontent.com/open-telemetry/semantic-conventions-genai/v0.1.0/model/gen-ai/gen-ai-system-instructions.json | `821a5e19900e6a47f7eb00f959576862d5684813a57cfae84b199b645fc32d28` |
| `gen-ai-retrieval-documents.json` | OpenTelemetry GenAI conventions 0.1.0, `gen_ai.retrieval.documents` (Apache-2.0) | https://raw.githubusercontent.com/open-telemetry/semantic-conventions-genai/v0.1.0/model/gen-ai/gen-ai-retrieval-documents.json | `051d5e2f31789949763fc27c69356e8e5cfb7067fe6262a2a24066a7a474af29` |
| `ag-ui-1.0.json` | AG-UI 1.0 (MIT) | https://docs.ag-ui.com/spec/1.0/schema.json | `4b5c93226838a0e72d88e6c5df20633c686c49fcb75d9be2815c6cbf9e48e71a` |
| `open-responses-2026-04-24.json` | Open Responses 2026-04-24 (Apache-2.0) | https://www.openresponses.org/openapi/2026-04-24/openapi.json | `d598753c3a86fd8a2434828fe39dcc8786a7a694bbe46080a0d24c9fa40e72df` |
| `mcp-apps-2026-01-26.json` | MCP Apps 2026-01-26, the schema of its SDK 2.0.3 | https://raw.githubusercontent.com/modelcontextprotocol/ext-apps/82221c0c8ce7661efa6771c9d461511b1650495f/src/generated/schema.json | `e9af2289956641a266d99273facb746c2023bae48567d64bb83c63aadecb856f` |

The SARIF and OpenAPI 3.0 schemas are draft-04. Draft-04 and draft-07 differ
in those files only in the `id` keyword (draft-07 calls it `$id`) and in the
boolean form of `exclusiveMinimum` and `exclusiveMaximum` (draft-07 takes the
bound itself), so the loader rewrites both and compiles the schema as
draft-07. The AsyncAPI schemas are draft-07 bundles whose definitions carry
their own `$id`, including a copy of the draft-07 meta-schema; Ajv already
registers that one, so the loader drops the copy. The JSON Schema 2020-12
meta-schema comes from `ajv/dist/2020`. The shadcn registry schema refers to
the item schema by its URL, `https://ui.shadcn.com/schema/registry-item.json`,
so the loader registers the vendored item schema under that URL first. Both
shadcn schemas name draft-07 as `https://json-schema.org/draft-07/schema#`;
Ajv knows the meta-schema as `http://`, so the loader uses that name.

Ajv resolves `$dynamicRef` against the wrong scope in the OpenAPI schemas.
Each of them has one `$dynamicAnchor: meta`, so the loader rewrites
`$dynamicRef: "#meta"` to a `$ref` to that anchor's location, which has the
same meaning inside one document. The files on disk stay unchanged.

OpenAPI 3.3 has no published schema yet. The `3.3-preview` test removes the
draft-only fields and validates the rest against the 3.2 schema.
