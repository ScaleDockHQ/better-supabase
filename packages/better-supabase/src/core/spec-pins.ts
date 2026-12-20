/**
 * Versions of evolving specs and conventions the code follows. Moving a pin is
 * a minor release with a changeset (see the standards docs page).
 */
export const SPEC_PINS: {
  /** The database and shared attributes `better-supabase/otel` emits. */
  readonly otelSemconv: "1.46.0";
  /**
   * The GenAI conventions, released apart from the core ones since 1.42: the
   * `execute_tool` spans and the token names in `TOKEN_USAGE_ATTRIBUTES`.
   */
  readonly otelGenAi: "0.1.0";
  /**
   * OTLP/HTTP JSON that the webhooks block's `otlpLogs()` encoder writes and
   * the maintenance block's `parseOtlpMetrics` reads.
   */
  readonly otlp: "1.12.0";
  readonly mcp: "2026-07-28";
  /** The default OpenAPI version `createOpenApi` emits. */
  readonly openapi: "3.2.1";
  readonly openapi30: "3.0.4";
  readonly openapi31: "3.1.2";
  readonly openapi32: "3.2.1";
  /** `src/oas.md` on the `v3.3-dev` branch of OAI/OpenAPI-Specification. */
  readonly openapi33Preview: "2b37518";
  /**
   * OAI sig-security discussion #50, as of this date. Its author superseded it
   * in September 2026 with pull request sig-security#54, a separate vocabulary
   * that is still open, so the preview keeps the fields of the discussion.
   */
  readonly securityProfiles: "sig-security#50@2026-05-05";
  readonly overlay10: "1.0.0";
  readonly overlay11: "1.1.0";
  readonly overlay12: "1.2.0";
  readonly arazzo10: "1.0.1";
  readonly arazzo11: "1.1.0";
  readonly asyncapi30: "3.0.0";
  readonly asyncapi31: "3.1.0";
  /** OpenID AuthZEN Authorization API, the vocabulary of `Authorizer`. */
  readonly authzen: "1.0";
  readonly cloudevents: "1.0.2";
  readonly standardWebhooks: "1.0.0";
  readonly sarif: "2.1.0";
  readonly jsonSchema: "2020-12";
  readonly postgrestAggregates: "12";
  readonly serverTiming: "WD-20261102";
  /**
   * The npm release of `@stripe/sync-engine` whose first migration
   * (`dist/migrations/0000_initial_migration.sql`) the `stripe_sync` tables the
   * library reads come from. It names the package, not a Stripe API version.
   */
  readonly stripeSyncEngine: "1.0.32";
  readonly pgvector: "0.8";
  readonly ocsf: "1.9.0";
  readonly openfeature: "0.9.0";
  readonly scim: "2.0";
  /**
   * The Supabase SDK capability matrix (`capability-matrix/v3.0.0` in
   * `supabase/sdk`) whose `client.observability.diagnostic_logging` the
   * `diagnostics` option follows.
   */
  readonly supabaseSdkCapabilities: "3.0.0";
  /**
   * The `pg_jsonschema` release Supabase ships. It validates by draft-07, so
   * the schemas in check constraints are lowered to that dialect (ADR 1310).
   */
  readonly pgJsonschema: "0.3.3";
  /** The minor of `@supabase/lite` that `init --lite` adds. */
  readonly supabaseLite: "0.11";
  readonly aiMessage: "2";
  /** The PowerSync sync streams config edition `powersync streams` writes. */
  readonly powersyncSyncStreams: "3";
  readonly aiSdkUiMessageStream: "v1";
  readonly anthropicMemoryTool: "20250818";
  /** RFC 5545 recurrence rules expanded by the reminders block. */
  readonly rfc5545: "2009-09";
  /** RFC 4180 CSV read by `parseCsv` and written by `toCsv`. */
  readonly rfc4180: "2005-10";
  /**
   * ISO 4217 List One publication behind `better-supabase/commerce` minor
   * units.
   */
  readonly iso4217: "2026-09-17";
  /**
   * ISO 13616-1 edition behind the `iban` column and custom field format: the
   * electronic form and the mod 97 check digits.
   */
  readonly iso13616: "2020";
  /** ISO 20022 bank-to-customer statement versions `parseCamt053` reads. */
  readonly camt053v02: "camt.053.001.02";
  readonly camt053v08: "camt.053.001.08";
  /**
   * ISO 20022 customer credit transfer initiation `sepaCreditTransferXml`
   * writes.
   */
  readonly pain001v09: "pain.001.001.09";
  /**
   * ISO 20022 customer direct debit initiation `sepaDirectDebitXml` writes
   * (SEPA Core and B2B).
   */
  readonly pain008v08: "pain.008.001.08";
  /** SWIFT MT940 customer statement layout `parseMt940` reads. */
  readonly mt940: "SR2025";
  /**
   * CODA bank statement layout `parseCoda` reads: the version code of the
   * header record, which the Febelfin 2.x documents share.
   */
  readonly coda: "2";
  /** ISO 11649 creditor references the banking block matches on. */
  readonly iso11649: "2009";
  /**
   * FHIR R4 release whose base resources `better-supabase/fhir` maps to. It
   * stays on R4, which SMART App Launch deployments and national profiles use;
   * R5 renames resources and fields, so it would be a second mapping.
   */
  readonly fhirR4: "4.0.1";
  /**
   * CycloneDX 1.4 to 1.7 JSON BOMs the advisories block imports; this is the
   * newest.
   */
  /** CSV on the Web, the metadata next to exported CSV files. */
  readonly csvw: "2015-12-17";
  /** DCAT, the catalog of an export's files. */
  readonly dcat: "3";
  readonly cyclonedx: "1.7";
  /** SPDX 3.0 JSON-LD documents `parseSpdx` reads. */
  readonly spdx: "3.0.1";
  /** OASIS CSAF release `renderCsaf` and the `/.well-known/csaf` handler write. */
  readonly csaf: "2.0";
  /** OpenVEX release `renderOpenVex` writes. */
  readonly openvex: "0.2.0";
  /** OSV schema release the public vulnerability feed reads. */
  readonly osv: "1.9.3";
  /** CVSS 3.x release `parseCvss` scores; it reads 3.0 vectors too. */
  readonly cvss: "3.1";
  /** CVSS release whose CVSS-B score `parseCvss` looks up per MacroVector. */
  readonly cvss4: "4.0";
  /** EPSS model release behind the scores the public feed reads. */
  readonly epss: "v5";
  /**
   * The newest OASIS UBL release `fromUbl` reads. Each 2.x release accepts
   * every older 2.x document. A document type outside EN 16931 is written in
   * this one.
   */
  readonly ubl: "2.5";
  /**
   * The UBL release of the Invoice and CreditNote `toUbl` writes. CEN/TS
   * 16931-3-2 binds EN 16931 to UBL 2.1, and Peppol BIS Billing 3.0 and NLCIUS
   * follow it, so this stays 2.1 until they move.
   */
  readonly ublEn16931: "2.1";
  /** The European e-invoicing semantic model `toUbl` follows. */
  readonly en16931: "EN 16931-1:2017+A1:2019";
  /** The Peppol BIS Billing release in the documents' specification identifier. */
  readonly peppolBisBilling: "3.0";
  /**
   * The OpenPeppol BIS Billing 3.0 validation artefact release whose rule ids
   * `coreRulesValidator` checks (`E_INVOICE_ARTEFACTS.peppolBis`).
   */
  readonly peppolBisArtefacts: "3.0.22-hotfix";
  /**
   * The NLCIUS (SI-UBL 2.0) release in the specification identifier
   * `NLCIUS_CUSTOMIZATION`.
   */
  readonly nlcius: "1.0";
  /**
   * The NPa release of the SI-UBL 2.0 (NLCIUS) validation artefacts, mandatory
   * from 17 August 2026 (`E_INVOICE_ARTEFACTS.nlcius`).
   */
  readonly nlciusArtefacts: "2026-05";
  /**
   * The XRechnung version in the specification identifier
   * `XRECHNUNG_CUSTOMIZATION`. KoSIT's bundle for it is 3.0.2; the identifier
   * names major and minor only.
   */
  readonly xrechnung: "3.0";
  /**
   * The KoSIT validator configuration release (XRechnung Schematron 2.6.0)
   * whose `BR-DE-*` rules `xrechnungValidator` checks
   * (`E_INVOICE_ARTEFACTS.xrechnung`).
   */
  readonly xrechnungArtefacts: "2026-08-31";
  /** Peppol BIS Invoice Response major, named in the response's identifiers. */
  readonly peppolInvoiceResponse: "3";
  /**
   * The OpenPeppol post-award release whose order (T01), order response (T76),
   * despatch advice (T16) and catalogue (T19) `better-supabase/e-invoicing`
   * writes.
   */
  readonly peppolPostAward: "3.0.17";
  /**
   * The Factur-X release `toCii`, `fromCii` and `embedFacturX` follow. ZUGFeRD
   * 2.6 is the same specification. It applies from 4 January 2027.
   */
  readonly facturX: "1.10";
  /**
   * The UN/CEFACT release of the Cross Industry Invoice. CEN/TS 16931-3-3 binds
   * EN 16931 to D16B.
   */
  readonly ciiEn16931: "D16B";
  /**
   * OECD Standard Audit File for Tax (SAF-T) schema that
   * `better-supabase/audit-files` reads and writes.
   */
  readonly saftOecd: "2.00";
  /**
   * The older Dutch audit file (XAF) release that `better-supabase/audit-files`
   * reads, and writes with `version: "3.2"`.
   */
  readonly xaf: "3.2";
  /**
   * Dutch audit file release of `XmlAuditfileFinancieel4.0.xsd` (release pack
   * 4.0.3, 10 April 2025). From 1 January 2027 the tax authority accepts no
   * other, so `xafAdapter` writes it by default.
   */
  readonly xaf4: "4.0";
  /**
   * RFC 6902 JSON Patch that the versions block's `createPatch` writes and
   * `applyPatch` applies.
   */
  readonly rfc6902: "2013-04";
  /**
   * RFC 9396 `authorization_details` that delegated tokens and job envelopes
   * carry.
   */
  readonly rfc9396: "2023-05";
  /**
   * RFC 9864 fully specified JOSE algorithms; `Ed25519` is the alg the
   * signing-keys block can write instead of `EdDSA`.
   */
  readonly rfc9864: "2025-10";
  /**
   * RFC 8417 Security Event Tokens that the security-events block mints and
   * verifies.
   */
  readonly rfc8417: "2018-07";
  /**
   * RFC 8935 push delivery of SETs: the `set` webhook format and the receiver's
   * push endpoint.
   */
  readonly rfc8935: "2020-11";
  /**
   * RFC 8936 poll delivery of SETs that the transmitter serves and the receiver
   * runs.
   */
  readonly rfc8936: "2020-11";
  /**
   * OpenID Shared Signals Framework: metadata, streams, status and
   * verification.
   */
  readonly ssf: "1.0";
  /** OpenID CAEP event types in `CAEP_EVENTS`. */
  readonly caep: "1.0";
  /** OpenID RISC event types in `RISC_EVENTS`. */
  readonly risc: "1.0";
  /** RFC 9068 JWT access tokens that `accessTokenResolver` verifies. */
  readonly rfc9068: "2021-10";
  /** RFC 7591 client registration metadata the oauth-server block stores. */
  readonly rfc7591: "2015-07";
  /** RFC 7636 PKCE; the oauth-server block accepts only the S256 method. */
  readonly rfc7636: "2015-09";
  /**
   * RFC 8628 device authorization that the oauth-server block's device codes
   * follow.
   */
  readonly rfc8628: "2019-08";
  /**
   * RFC 9700 OAuth security best current practice behind code reuse and
   * redirect URI rules.
   */
  readonly rfc9700: "2025-01";
  /**
   * Draft-ietf-httpapi-ratelimit-headers revision behind `rateLimitHeader` and
   * the Hono and oRPC `rateLimit()`.
   */
  readonly ratelimitHeaders: "draft-12";
  /**
   * Draft-ietf-httpapi-idempotency-key-header revision that `createIdempotency`
   * answers by: 400 for a missing key, 422 for a reused one, 409 for a running
   * one.
   */
  readonly idempotencyKey: "draft-09";
  /**
   * The shadcn release whose registry schemas the `@better-supabase` items
   * follow.
   */
  readonly shadcnRegistry: "4.24.1";
  /** IMS LTI 1.3 core, the launch `verifyLtiLaunch` checks. */
  readonly lti: "1.3";
  /** IEEE 9274.1.1 xAPI, the statements the courses block writes. */
  readonly xapi: "2.0.0";
  /** 1EdTech Open Badges, the credential the courses export writes. */
  readonly openBadges: "3.0.3";
  /** HL7 SMART App Launch, the launch `createSmartLaunch` runs. */
  readonly smartAppLaunch: "2.2.0";
  /** HL7 CDS Hooks, the service API `createCdsHooksServer` serves. */
  readonly cdsHooks: "2.0";
  /**
   * Berlin Group NextGenPSD2 XS2A framework 1.3.x, the default of
   * `berlinGroupFeed`. The Berlin Group moved it to its archive, but many banks
   * still serve it.
   */
  readonly berlinGroupXs2a: "1.3.12";
  /**
   * Berlin Group openFinance PSD2 Compliance V2 Suite, XS2A API Implementation
   * Guidelines: `berlinGroupFeed({ version: "2" })`.
   */
  readonly berlinGroupXs2aV2: "2.4.2";
  /**
   * C2PA technical specification, the manifest a `C2paReader` reports on. A
   * reader may still report manifests of 2.2 and later.
   */
  readonly c2pa: "2.5";
  /** W3C ODRL Information Model, the policy the DAM exports. */
  readonly odrl: "2.2";
  /** Sitemaps.org protocol, the sitemaps the content block writes. */
  readonly sitemaps: "0.9";
  /**
   * RFC 9309 Robots Exclusion Protocol, the `robots.txt` the content block
   * writes.
   */
  readonly rfc9309: "2022-09";
  /** W3C JSON-LD, the structured data the content block writes. */
  readonly jsonLd: "1.1";
  /** RFC 6350 vCard 4.0 that the contacts block imports and exports. */
  readonly rfc6350: "2011-08";
  /**
   * OpenID for Verifiable Credential Issuance, the verifiable-credentials
   * issuer.
   */
  readonly openid4vci: "1.0";
  /** OpenID for Verifiable Presentations, the verifiable-credentials verifier. */
  readonly openid4vp: "1.0";
  /**
   * RFC 9901 Selective Disclosure for JWTs, as the verifiable-credentials block
   * writes and reads.
   */
  readonly sdJwt: "RFC 9901";
  /** SD-JWT-based Verifiable Credentials (`dc+sd-jwt`). */
  readonly sdJwtVc: "draft-28";
  /** IETF Token Status List the SD-JWT VC status reference points at. */
  readonly tokenStatusList: "draft-22";
  /** W3C Verifiable Credentials Data Model, the `jwt_vc_json` payload. */
  readonly vcDataModel: "2.0";
  /** W3C Bitstring Status List, the revocation list of a W3C credential. */
  readonly bitstringStatusList: "1.0";
  /**
   * W3C Web Authentication Level 3, a Recommendation, for the passkey factor of
   * the mfa block.
   */
  readonly webauthn: "3";
  /**
   * The TypeScript 7.1 content mapper protocol version (7.1.0-beta to 7.1.2)
   * that `better-supabase/mapper` speaks.
   */
  readonly typescriptContentMapper: "1";
  /** Agentic Commerce Protocol revision the `agent-checkout` sessions follow. */
  readonly acp: "2026-04-17";
  /** Universal Commerce Protocol revision the `agent-checkout` sessions follow. */
  readonly ucp: "2026-08-25";
  /** Agent Payments Protocol release behind the `agent-checkout` mandates. */
  readonly ap2: "0.2";
  /** X402 protocol version of the `PAYMENT-REQUIRED` helpers. */
  readonly x402: "2";
  /**
   * A2A protocol version of the Agent Card and the task endpoint. The card
   * carries major and minor; specification release 1.0.1 keeps it.
   */
  readonly a2a: "1.0";
  /** AG-UI protocol version `createAgUiHandler` speaks (released 2026-09-17). */
  readonly agUi: "1.0";
  /** Open Responses specification `createResponsesHandler` follows. */
  readonly openResponses: "2026-04-24";
  /** MCP Apps extension (`io.modelcontextprotocol/ui`) of the `uiResources`. */
  readonly mcpApps: "2026-01-26";
  /** WebMCP Draft Community Group Report (30 September 2026) behind `webmcp`. */
  readonly webmcp: "CG-2026-09-30";
  /** Regulation (EU) 2022/2065 (Digital Services Act), OJ L 277, 27.10.2022. */
  readonly euDsa: "2022/2065";
  /** Directive (EU) 2022/2555 (NIS2), OJ L 333, 27.12.2022. */
  readonly euNis2: "2022/2555";
  /** Regulation (EU) 2022/2554 (DORA), OJ L 333, 27.12.2022. */
  readonly euDora: "2022/2554";
  /** Regulation (EU) 2024/2847 (Cyber Resilience Act), OJ L, 20.11.2024. */
  readonly euCra: "2024/2847";
  /** Regulation (EU) 2016/679 (GDPR), OJ L 119, 4.5.2016. */
  readonly euGdpr: "2016/679";
  /** W3C Global Privacy Control, Working Draft of 24 September 2026. */
  readonly gpc: "WD-20260924";
  /**
   * IAB Europe TCF: TC strings of policy version 4 and later, which TCF 2.2
   * introduced, by revision 2.4 of the string format document. Revision 2.3
   * made the Disclosed Vendors segment mandatory.
   */
  readonly iabTcf: "2.2";
  /** IAB Tech Lab Global Privacy Platform string specification. */
  readonly iabGpp: "1.1";
  /**
   * NIST OSCAL release whose catalog, profile and assessment-results models are
   * read and written.
   */
  readonly oscal: "1.2.3";
  /**
   * The Nmbrs variable wage components file import that `nmbrsPayrollFormat`
   * writes. The public help center is the only source, and it does not print
   * the column layout, so the value is the date the layout was assumed.
   */
  readonly nmbrsImport: "variable-components-2026-12";
  /**
   * The Loket.nl "variabele gegevens" file import that `loketPayrollFormat`
   * writes. As for Nmbrs, the layout is assumed as of this date.
   */
  readonly loketImport: "variable-data-2026-12";
  /** HTTP Message Signatures, for signed agent requests. */
  readonly rfc9421: "2024-02";
  /** Digest Fields: the `Content-Digest` a signature covers. */
  readonly rfc9530: "2024-02";
  /** Structured Field Values for HTTP, without Dates and Display Strings. */
  readonly rfc9651: "2024-09";
  /** The IETF Web Bot Auth profile that names the agent of a request. */
  readonly webBotAuth: "draft-ietf-webbotauth-httpsig-protocol-00";
  /**
   * The AFAS Profit "Looncomponenten (variabel)" import file that
   * `afasPayrollFormat` writes. As for Nmbrs, the layout is assumed as of this
   * date.
   */
  readonly afasImport: "variable-components-2026-12";
  /** RFC 8785 JSON Canonicalization Scheme of `jcs()`. */
  readonly rfc8785: "2020-06";
  /** RFC 8058 one-click unsubscribe. */
  readonly rfc8058: "2017-01";
  /** Web Push protocol, message encryption and VAPID. */
  readonly webPush: "RFC 8030, 8291, 8292";
  /** RFC 7946 GeoJSON. */
  readonly rfc7946: "2016-08";
  /** UNCL5305 duty or tax category codes and the VATEX exemption list. */
  readonly uncl5305: "D.16B";
  /**
   * UN/ECE Recommendation 20 units of measure. `UNECE_REC20` holds only codes
   * that the EN 16931 rule BR-CL-23 accepts too.
   */
  readonly unecerec20: "Rev 17";
  /** GS1 General Specifications for GTIN, GLN, SSCC and Digital Link. */
  readonly gs1GenSpecs: "26.0";
  /** IPTC NewsCodes digital source type vocabulary, by its release date. */
  readonly iptcDigitalSourceType: "2024-10-23";
  /** IETF aipref vocabulary draft that `contentUsageOf()` reads. */
  readonly aiprefVocab: "draft-ietf-aipref-vocab-09";
  /** IETF aipref attachment draft (HTTP header and robots.txt rule). */
  readonly aiprefAttach: "draft-ietf-aipref-attach-05";
  /** Unicode emoji data behind the reactions block's RGI check. */
  readonly unicodeEmoji: "18.0";
  /** OpenID Connect Back-Channel Logout. */
  readonly backChannelLogout: "1.0";
  /** W3C Trace Context carried on emitted events. */
  readonly traceContext: "Level 1";
  /** RFC 6266 Content-Disposition. */
  readonly rfc6266: "2011-06";
  /** UCUM units of observation values. */
  readonly ucum: "2.3";
  /** Kantara Consent Receipt Specification. */
  readonly consentReceipt: "1.1";
} = {
  otelSemconv: "1.46.0",
  otelGenAi: "0.1.0",
  otlp: "1.12.0",
  mcp: "2026-07-28",
  openapi: "3.2.1",
  openapi30: "3.0.4",
  openapi31: "3.1.2",
  openapi32: "3.2.1",
  openapi33Preview: "2b37518",
  securityProfiles: "sig-security#50@2026-05-05",
  overlay10: "1.0.0",
  overlay11: "1.1.0",
  overlay12: "1.2.0",
  arazzo10: "1.0.1",
  arazzo11: "1.1.0",
  asyncapi30: "3.0.0",
  asyncapi31: "3.1.0",
  authzen: "1.0",
  cloudevents: "1.0.2",
  standardWebhooks: "1.0.0",
  sarif: "2.1.0",
  jsonSchema: "2020-12",
  postgrestAggregates: "12",
  serverTiming: "WD-20261102",
  stripeSyncEngine: "1.0.32",
  pgvector: "0.8",
  ocsf: "1.9.0",
  openfeature: "0.9.0",
  scim: "2.0",
  supabaseSdkCapabilities: "3.0.0",
  pgJsonschema: "0.3.3",
  supabaseLite: "0.11",
  aiMessage: "2",
  powersyncSyncStreams: "3",
  aiSdkUiMessageStream: "v1",
  anthropicMemoryTool: "20250818",
  rfc5545: "2009-09",
  rfc4180: "2005-10",
  iso4217: "2026-09-17",
  iso13616: "2020",
  camt053v02: "camt.053.001.02",
  camt053v08: "camt.053.001.08",
  pain001v09: "pain.001.001.09",
  pain008v08: "pain.008.001.08",
  mt940: "SR2025",
  coda: "2",
  iso11649: "2009",
  fhirR4: "4.0.1",
  csvw: "2015-12-17",
  dcat: "3",
  cyclonedx: "1.7",
  spdx: "3.0.1",
  csaf: "2.0",
  openvex: "0.2.0",
  osv: "1.9.3",
  cvss: "3.1",
  cvss4: "4.0",
  epss: "v5",
  ubl: "2.5",
  ublEn16931: "2.1",
  en16931: "EN 16931-1:2017+A1:2019",
  peppolBisBilling: "3.0",
  peppolBisArtefacts: "3.0.22-hotfix",
  nlcius: "1.0",
  nlciusArtefacts: "2026-05",
  xrechnung: "3.0",
  xrechnungArtefacts: "2026-08-31",
  peppolInvoiceResponse: "3",
  peppolPostAward: "3.0.17",
  facturX: "1.10",
  ciiEn16931: "D16B",
  saftOecd: "2.00",
  xaf: "3.2",
  xaf4: "4.0",
  rfc6902: "2013-04",
  rfc9396: "2023-05",
  rfc9864: "2025-10",
  rfc8417: "2018-07",
  rfc8935: "2020-11",
  rfc8936: "2020-11",
  ssf: "1.0",
  caep: "1.0",
  risc: "1.0",
  rfc9068: "2021-10",
  rfc7591: "2015-07",
  rfc7636: "2015-09",
  rfc8628: "2019-08",
  rfc9700: "2025-01",
  ratelimitHeaders: "draft-12",
  idempotencyKey: "draft-09",
  shadcnRegistry: "4.24.1",
  lti: "1.3",
  xapi: "2.0.0",
  openBadges: "3.0.3",
  smartAppLaunch: "2.2.0",
  cdsHooks: "2.0",
  berlinGroupXs2a: "1.3.12",
  berlinGroupXs2aV2: "2.4.2",
  c2pa: "2.5",
  odrl: "2.2",
  sitemaps: "0.9",
  rfc9309: "2022-09",
  jsonLd: "1.1",
  rfc6350: "2011-08",
  openid4vci: "1.0",
  openid4vp: "1.0",
  sdJwt: "RFC 9901",
  sdJwtVc: "draft-28",
  tokenStatusList: "draft-22",
  vcDataModel: "2.0",
  bitstringStatusList: "1.0",
  webauthn: "3",
  typescriptContentMapper: "1",
  acp: "2026-04-17",
  ucp: "2026-08-25",
  ap2: "0.2",
  x402: "2",
  a2a: "1.0",
  agUi: "1.0",
  openResponses: "2026-04-24",
  mcpApps: "2026-01-26",
  webmcp: "CG-2026-09-30",
  euDsa: "2022/2065",
  euNis2: "2022/2555",
  euDora: "2022/2554",
  euCra: "2024/2847",
  euGdpr: "2016/679",
  gpc: "WD-20260924",
  iabTcf: "2.2",
  iabGpp: "1.1",
  oscal: "1.2.3",
  nmbrsImport: "variable-components-2026-12",
  loketImport: "variable-data-2026-12",
  rfc9421: "2024-02",
  rfc9530: "2024-02",
  rfc9651: "2024-09",
  webBotAuth: "draft-ietf-webbotauth-httpsig-protocol-00",
  afasImport: "variable-components-2026-12",
  rfc8785: "2020-06",
  rfc8058: "2017-01",
  webPush: "RFC 8030, 8291, 8292",
  rfc7946: "2016-08",
  uncl5305: "D.16B",
  unecerec20: "Rev 17",
  gs1GenSpecs: "26.0",
  iptcDigitalSourceType: "2024-10-23",
  aiprefVocab: "draft-ietf-aipref-vocab-09",
  aiprefAttach: "draft-ietf-aipref-attach-05",
  unicodeEmoji: "18.0",
  backChannelLogout: "1.0",
  traceContext: "Level 1",
  rfc6266: "2011-06",
  ucum: "2.3",
  consentReceipt: "1.1",
};
