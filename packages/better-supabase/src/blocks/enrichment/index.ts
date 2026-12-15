export {
  createEnrichment,
  type EnrichOptions,
  type Enrichment,
  type EnrichmentOptions,
  type EnrichmentPeopleOptions,
  type EnrichmentReport,
  type EnrichmentResult,
  type EnrichmentSubject,
} from "./enrichment.ts";

export {
  domainOf,
  enrichmentProviderOf,
  peopleDataLabsEnrichment,
  type CompanyLookup,
  type CompanyProfile,
  type EnrichmentProvider,
  type PeopleDataLabsOptions,
  type PersonLookup,
  type PersonProfile,
} from "./providers.ts";

export {
  createFakeBusinessRegistry,
  createFakeCreditScoreNotifier,
  createFakeCreditScores,
  diffRegistryRecords,
  monitorCreditScore,
  refreshBusinessRegistry,
  type BusinessRegistryPort,
  type CreditScore,
  type CreditScoreAlert,
  type CreditScoreCheck,
  type CreditScoreNotifier,
  type CreditScorePort,
  type FakeBusinessRegistry,
  type FakeCreditScoreNotifier,
  type FakeCreditScores,
  type RegistryAddress,
  type RegistryChange,
  type RegistryRecord,
  type RegistryRefresh,
} from "./monitoring.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
  type BlockHooks,
  type BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
  type BlockTransport,
  type RpcClient,
} from "../../core/block-transport.ts";

export { enrichmentBlock } from "./manifest.ts";

export { enrichmentEvents } from "./events.ts";

export type { EnrichmentEvents } from "./events.ts";
