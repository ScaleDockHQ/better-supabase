export {
  chunk,
  type ChunkOptions,
  type ChunkPosition,
  type KnowledgeChunk,
} from "./chunking.ts";

export {
  createKnowledge,
  type EmbedResult,
  type Embedder,
  embedVectors,
  headingContext,
  type Knowledge,
  type KnowledgeDocument,
  type KnowledgeHit,
  type KnowledgeInvalidated,
  type KnowledgeModelCount,
  type KnowledgeNeighbour,
  type KnowledgeRecall,
  type KnowledgeHooks,
  type KnowledgeOptions,
  type KnowledgeQuery,
  type KnowledgeScope,
  type KnowledgeSearchOptions,
  type KnowledgeStatus,
  type KnowledgeSubject,
  type NewKnowledgeDocument,
  type PrepareChunksInput,
  textExtract,
} from "./knowledge.ts";

export {
  DOCX_TYPE,
  PDF_TYPE,
  docxExtractor,
  extractors,
  pdfExtractor,
  type DocxModule,
  type ExtractorFile,
  type KnowledgeExtractor,
  type PdfModule,
} from "./extractors.ts";

export {
  contentUsageOf,
  type ContentUsage,
  type ContentUsageOutcome,
  type ContentUsageRobotsTxt,
} from "./content-usage.ts";

export {
  createUrlSource,
  htmlToText,
  type UrlIngestInput,
  type UrlResyncResult,
  type UrlSource,
  type UrlSourceOptions,
} from "./url-source.ts";

export type {
  KnowledgeCollection,
  KnowledgeCollectionGrant,
  KnowledgeCollections,
  KnowledgeGrantee,
  KnowledgeVisibility,
  NewKnowledgeCollection,
} from "./collections.ts";

export {
  aiReadiness,
  type KnowledgeFeedbackReason,
  type KnowledgeQuality,
  type KnowledgeQualityMethods,
  type KnowledgeReadiness,
  type ReadinessCheck,
  type ReadinessOptions,
  type StaleKnowledgeDocument,
} from "./quality.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport } from "../../core/block-transport.ts";

export { knowledgeBlock } from "./manifest.ts";
