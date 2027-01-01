export { BetterSupabase, createSupabase } from "./core/define.ts";

export { decodeRpcReturn, registerRpcReturn } from "./schema/rpc-returns.ts";

export type {
  ConnectOptions,
  SupabaseOptions,
  RpcDefinition,
} from "./core/define-types.ts";

export { formatPageTotal } from "./core/page-total.ts";

export type { FormatPageTotalOptions, PageTotal } from "./core/page-total.ts";

export { EMPTY_STATS, recordStats, StatsRecorder } from "./core/stats.ts";

export type { DbStats } from "./core/stats.ts";

export {
  AsyncResult,
  defineBetterResultErrors,
  err,
  fromBetterResult,
  ok,
  toBetterResult,
  toDbError,
} from "./core/result.ts";

export type {
  BetterResultApi,
  BetterResultErr,
  BetterResultErrors,
  BetterResultOk,
  BetterResultValue,
  DbErrorClass,
  DbErrorClasses,
  DbErrorFactory,
  DbErrorInput,
  DbErrorRule,
  DbErrorTarget,
  Err,
  MappedDbError,
  Ok,
  Result,
} from "./core/result.ts";

export {
  isPostgrestErrorCode,
  isPostgrestJwtError,
  POSTGREST_ERROR_CODES,
  postgrestErrorCode,
} from "./core/postgrest-codes.ts";

export type {
  PostgrestErrorCode,
  PostgrestJwtErrorCode,
} from "./core/postgrest-codes.ts";

export {
  DbException,
  dbError,
  dbErrorOfStatus,
  isCheck,
  isConflict,
  isDbError,
  isRaised,
  invalidInput,
  isForeignKey,
  mapDbError,
  matchDbError,
  statusOf,
} from "./core/errors.ts";

export type {
  DbError,
  DbErrorKind,
  DbErrorKinds,
  DbErrorMatchers,
  DbErrorOf,
  ErrorMapper,
  InputField,
  RawDbError,
  ValidationIssue,
} from "./core/errors.ts";

export {
  isStaleWrite,
  STALE_WRITE,
  staleWriteError,
} from "./core/stale-write.ts";

export type { ExpectedVersion } from "./core/stale-write.ts";

export type {
  IdempotencyClaims,
  IdempotencyOption,
} from "./core/idempotent-write.ts";

export { createErrorMessages } from "./core/error-messages.ts";

export type { ErrorMessages } from "./core/error-messages.ts";

export { definePlugin, PLUGIN_API_VERSION } from "./core/plugin.ts";

export { validation } from "./core/validation.ts";

export type { TableValidators, ValidationOptions } from "./core/validation.ts";

export { defineRepository } from "./core/define-repository.ts";

export type { TableRepositoryExtension } from "./core/define-repository.ts";

export {
  cacheTargetOf,
  memoryCache,
  rowKey,
  rpcCacheTargets,
} from "./core/cache.ts";

export { isQuerySpec, specTables } from "./core/spec.ts";

export type {
  FunctionSpec,
  FunctionSpecOptions,
  InferResult,
  QuerySpec,
  ReadMethod,
  Specs,
  TableSpecs,
} from "./core/spec.ts";

export { defineReadSet, isReadSet, readSetTables } from "./core/read-set.ts";

export { blockRead } from "./core/block-reads.ts";

export type {
  BlockRead,
  BlockReadMap,
  BlockReadSpecs,
} from "./core/block-reads.ts";

export { readTypeSource } from "./core/read-type.ts";

export type { InferReadType, ReadType } from "./core/read-type.ts";

export type {
  ReadSetGate,
  RecordReadOptions,
  RecordSummaryRead,
} from "./core/spec.ts";

export type {
  InferReadSetParams,
  ReadSet,
  ReadSetAuth,
  ReadSetOptions,
  ReadSetParams,
  ReadSetParamType,
  ReadSetParamTypes,
  ReadSetParamValue,
  ReadSetResult,
} from "./core/read-set.ts";

export { invalidationTargets, touchedTables } from "./ir/tables.ts";

export type { CacheAdapter, CacheTarget, MemoryCache } from "./core/cache.ts";

export { consoleLogger, silentLogger } from "./core/logger.ts";

export type { LogFields, Logger } from "./core/logger.ts";

export { postgrestCompiler } from "./core/compiler.ts";

export type { Compiler } from "./core/compiler.ts";

export type {
  Actor,
  AnyPlugin,
  ApplyExtension,
  CallOptions,
  ExtensionOf,
  ExtensionsOf,
  NoExtension,
  WithExtension,
  HasFlag,
  HookParams,
  MutationEvent,
  MutationIntent,
  MutationKind,
  Plugin,
  RepositoryApi,
  RepositoryExtension,
  RequestContext,
} from "./core/plugin.ts";

export type {
  ExecuteContext,
  ExecuteResult,
  Executor,
  ExplainOptions,
  RpcContext,
} from "./core/executor.ts";

export { explainQueries } from "./core/explain.ts";

export type { ExplainedQuery } from "./core/explain.ts";

export {
  explainPostgrest,
  postgrestExecutor,
} from "./core/postgrest-executor.ts";

export type {
  PostgrestClientLike,
  PostgrestExecutorOptions,
} from "./core/postgrest-executor.ts";

export { EventHub } from "./core/events.ts";

export type {
  AuthEvent,
  AuthOutageEvent,
  BetterSupabaseEvents,
  ErrorEvent,
  EventHandler,
  EventName,
  MutationNotice,
  QueryEvent,
  RefreshEvent,
  RpcNotice,
} from "./core/events.ts";

export type {
  BlockEvent,
  BlockEventType,
  EventMap,
  Events,
} from "./core/block-events.ts";

export type { BucketRegistry, BucketsHelper } from "./core/db-buckets.ts";

export type {
  ApiOptions,
  BlocksHelper,
  DbBlockSource,
  DbExtras,
  DbOf,
} from "./core/db-blocks.ts";

export type { Policy, PolicyDecision } from "./core/policy.ts";

export type {
  ConflictTarget,
  CursorPage,
  CursorPageParams,
  Db,
  DbHelpers,
  DeleteOptions,
  DeleteExt,
  FindExt,
  GetKey,
  ManyResult,
  ManyWriteOptions,
  OffsetPage,
  OffsetPageOptions,
  OffsetRangeOptions,
  PageOf,
  Repository,
  RepositoryOf,
  Returned,
  RowFilter,
  RpcOptions,
  UpdateOptions,
  UpsertOptions,
  UpsertManyOptions,
  WriteOptions,
  WriteManyOptions,
} from "./core/repository-types.ts";

export { encodeCursor, decodeCursor } from "./core/cursor.ts";

export {
  fromProblem,
  isProblem,
  PROBLEM_CONTENT_TYPE,
  PROBLEM_TYPE_BASE,
  problemNotFound,
  problemResponse,
  QUOTA_EXCEEDED_TYPE,
  statusProblem,
  toProblem,
} from "./core/problem.ts";

export type {
  BlockProblemOptions,
  ProblemDetails,
  ProblemError,
  ProblemFormat,
  ProblemOptions,
  ProblemResponseOptions,
} from "./core/problem.ts";

export {
  exportTranslations,
  importTranslations,
  isLocaleTag,
  localeChain,
  translate,
  translationColumns,
} from "./core/translations.ts";

export type { Translations } from "./core/translations.ts";

export { validate } from "./core/standard.ts";

export type { StandardSchemaV1 } from "./core/standard.ts";

export { tableSchema } from "./core/table-schema-object.ts";

export type {
  FieldSpec,
  StandardJSONSchemaV1,
  TableSchema,
  TableSchemaSpec,
} from "./core/table-schema.ts";

export { SPEC_PINS } from "./core/spec-pins.ts";

export { contractSchema } from "./schema/contract.ts";

export type { Contract, ContractIdentity } from "./schema/contract.ts";

export { defineSchema, defineTable, tableMeta } from "./schema/define.ts";

export type { TableModule } from "./schema/define.ts";

export type { EnrichDatabase } from "./schema/enrich.ts";

export type { StoragePath } from "./storage/path.ts";

export type * from "./schema/types.ts";

export type { TextSearchParams } from "./core/search.ts";

export type * from "./ir/args.ts";

export type * from "./ir/types.ts";

export { escapeLike } from "./ir/escape-like.ts";

export { decodeRows } from "./ir/codec.ts";

export { encodeValue } from "./ir/wire.ts";

export {
  isInstant,
  isPlainDate,
  isPlainDateTime,
  isPlainTime,
  isZonedDateTime,
  provideTemporal,
} from "./core/temporal.ts";

export { and, column, not, or } from "./ir/types.ts";

export { scopeCondition, scopeOperation, scopeSelection } from "./ir/scope.ts";

export type { ScopeFor } from "./ir/scope.ts";

export { simplify } from "./ir/simplify.ts";

export { compilePostgrest } from "./compile/postgrest.ts";

export type {
  PlanFilter,
  PlanLimit,
  PlanOrder,
  PostgrestPlan,
} from "./compile/postgrest.ts";

export { toCamel, toSnake } from "./casing/index.ts";
