export {
  customContracts,
  moduleBody,
  moduleBodyCached,
  moduleTopics,
  renderBlocks,
} from "./render.ts";

export { legacyOptionTables, legacyOptionTarget } from "./legacy-options.ts";

export { unusedDeclaredColumns, type UnusedColumn } from "./unused-columns.ts";

export { clientNotNull } from "./client-functions.ts";

export { recordedMachines } from "./machine-events.ts";

export type { RecordedMachines } from "./machine-events.ts";

export { moduleContext, redundantNulls } from "./module-context.ts";

export { isBlockSqlIdType, moduleIdType, MODULE_ID_TYPES } from "./context.ts";

export { adoptedTablesOf, moduleDeprecations, upgradePlan } from "./upgrade.ts";

export {
  UPGRADE_FLOOR_RELEASE,
  UPGRADE_FLOOR_VERSIONS,
  UpgradeFloorError,
  upgradeFloor,
} from "./upgrade-floor.ts";

export { collectDefaultReads, type DefaultRead } from "./default-reads.ts";

export {
  moduleRenderStats,
  setModuleRenderStore,
  type ModuleRenderEntry,
  type ModuleRenderStore,
} from "./pipeline/module-cache.ts";

export { renderKey } from "./pipeline/render-key.ts";

export { entityRenamePlan } from "./entity-upgrade.ts";

export {
  moduleDataDir,
  moduleDir,
  moduleFilePaths,
  structuredObjectPath,
  type SqlFileLayout,
  type SqlObjectTarget,
} from "./paths.ts";

export {
  extractSqlObjects,
  groupStatementsByOwner,
  routineFamilyOf,
  splitSqlWithComments,
  type SqlObjectKind,
  type SqlStatementMeta,
  type StructuredSqlGroup,
} from "./structured.ts";

export {
  compareSqlLayouts,
  type LayoutChangeEntry,
  type LayoutConversionReport,
  type LayoutDependencyChange,
  type SqlFileOwnershipSummary,
} from "./layout-report.ts";

export {
  blockFileState,
  isModuleDataFile,
  moduleFileVersion,
  sameBlockFile,
} from "./markers.ts";

export {
  modulePermissionKeys,
  moduleEventTriggers,
  moduleHidingColumns,
  moduleSchemaExtensions,
} from "./introspect.ts";

export { blockSqlVersion } from "./module-types.ts";

export { moduleSource, resolveBlocks, SQL_MODULES } from "./registry.ts";

export {
  metricsBackfillFunction,
  seedDefaultsFunctions,
} from "./seed-functions.ts";

export type { SeedDefaultsFunction } from "./seed-functions.ts";

export {
  blockFunction,
  blockTables,
  type BlockTable,
  type BlockTables,
} from "./block-tables.ts";

export { instanceFunctions } from "./instance-functions.ts";

export {
  DEFAULT_ROLES,
  defaultOperationKey,
} from "./modules/permissions-model.ts";

export {
  APP_TABLES_MARKER,
  APP_TABLES_MODULE,
  appTablesFiles,
} from "./modules/app-tables.ts";

export { PRELUDE_FUNCTIONS, PRELUDE_MODULE } from "./pipeline/prelude.ts";

export { UNSCOPED_MODULE } from "./pipeline/unscoped.ts";

export { DATABASE_POLICY_TRIGGERS } from "./modules/database-policies.ts";

export { resolveBlock } from "../config/blocks.ts";

export { appTableEventTypes } from "../config/app-tables.ts";

export { BLOCK_OPTION_SCHEMAS } from "../blocks/options-registry.ts";

export type { BlockOptionsRegistry } from "../blocks/options-registry.ts";

export type { InstalledBlock, BlockSqlUpgradePlan } from "./upgrade.ts";

export type { BelowUpgradeFloor } from "./upgrade-floor.ts";

export type { EntityRenamePlan, EntityRenameStep } from "./entity-upgrade.ts";

export type {
  BlockSqlDeprecation,
  BlockSqlAccessProvider,
  BlockSqlFile,
  BlockSqlLayout,
  BlockSqlEntitlementsProvider,
  BlockSqlTestFile,
  BlockSqlUpgrade,
  BlockSql,
  OwnView,
} from "./module-types.ts";

export type { BlockSqlExtension, BlockSqlPermissionKey } from "./introspect.ts";

export type { BlockSqlIdType } from "./context.ts";

export type { BlockSqlTopic } from "./render.ts";

export {
  clearMemo,
  isMemoized,
  memoStats,
  memoized,
  setMemoBackend,
} from "./result-memo.ts";

export type { MemoBackend } from "./result-memo.ts";

export { excludedColumns, resolveExposeColumns } from "./expose-columns.ts";

export {
  auditExemptTag,
  grantExpose,
  grantTag,
  lifecycleTag,
  sameTenantTag,
  splitList,
  TABLE_FACT_TAGS,
  type GrantFact,
  type LifecycleFact,
  type SameTenantFact,
} from "./table-facts.ts";

export type {
  DeclaredForeignKey,
  DeclaredView,
  OwnIndex,
  PolicyGrant,
} from "./layout-types.ts";

export {
  type DataExportPlan,
  dataExportPlan,
  SECRET_COLUMNS,
} from "./modules/data-lifecycle-secrets.ts";

export { sameTenantColumn, sameTenantTrigger } from "./modules/tenant-same.ts";

export { fieldSubjects } from "./modules/custom-fields-keyed.ts";

export { unguardedFieldTypes } from "./modules/custom-fields-write.ts";

export { expiredFlagsQuery } from "./flag-lifecycle.ts";

export { tenantsQuery, type TenantQuery } from "./tenant-query.ts";

export { subjectColumns } from "./subject-registry.ts";

export type { AuditedTable } from "./layout-types.ts";

export { blockReadRoles, rolesGranting } from "./read-roles.ts";

export type { ReadRolesModule } from "./read-roles.ts";

export {
  appValues,
  checkedValueMaps,
  type ValueMap,
  type ValueMaps,
} from "./value-maps.ts";

export {
  approverForNamesRequest,
  resolveProviderSql,
  SCOPE_ID_TYPES,
  scopeProblems,
  sameTemplateFunction,
  templateFunctions,
  templatePlaceholderProblems,
} from "../core/access-sql.ts";

export { AUDIT_CATEGORIES } from "./audit-actions.ts";

export type {
  AuditCategory,
  BlockSqlAction,
  BlockSqlAudit,
  BlockSqlEmit,
} from "./audit-actions.ts";

export { contractSignature } from "./context.ts";

export type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlNames,
  BlockSqlTableSpec,
} from "./context.ts";

export { moduleLayout } from "./layout.ts";

export { migrationOptionUses } from "./migration-options.ts";

export { sharedRolesProblems } from "./shared-roles.ts";

export type { MigrationOptionUse } from "./migration-options.ts";

export { compileReadSet, compileReadSets } from "./read-sets.ts";

export type { CompiledReadSet } from "./read-sets.ts";

export { hasColumnAccess } from "../config/app-access.ts";

export { scopePolicyName } from "./modules/app-table-enrich.ts";

export { notNullCheckName } from "./shared.ts";

export { TENANT_SCOPE_NAMES, TENANT_SCOPE_POLICY } from "./tenant-scope.ts";

export { appTablePolicyNotes, widenedCommands } from "./policy-cover.ts";

export { bsbPolicyName } from "./policy-names.ts";

export {
  catalogPolicy,
  maskSql,
  policy,
  getGrants,
  getPolicies,
  readPolicy,
  renderPolicy,
} from "./policy.ts";

export type {
  Grant,
  Policy,
  PolicyCommand,
  PolicyInput,
  ReadPolicy,
  RenderPolicyOptions,
} from "./policy.ts";

export {
  disallowedPolicyCalls,
  isRule,
  POLICY_FUNCTIONS,
  policyFunctionsSql,
  getRulePolicies,
  renderRule,
  renderRulePolicy,
  rulePolicy,
} from "./policy-rule.ts";

export type {
  PolicyFunctionsOptions,
  ReadRulePolicy,
  Rule,
  RuleOperator,
  RulePolicy,
  RulePolicyInput,
  RuleValue,
} from "./policy-rule.ts";

export {
  commentOnTableSql,
  formatBsbComment,
  parseBsbComment,
  setBsbTag,
} from "./bsb-tags.ts";

export type { BsbComment, BsbTag } from "./bsb-tags.ts";

export {
  createsTable,
  isTableFeature,
  setFeatureStatement,
  setTableFeature,
  TABLE_FEATURES,
  tableFeatures,
  tableTagComments,
} from "./table-features.ts";

export type { TableFeature } from "./table-features.ts";

export {
  isRenderedFeature,
  RENDERED_FEATURES,
  renderTagBlock,
  setTagBlock,
} from "./tag-statements.ts";

export type {
  AccessPolicy,
  AccessPolicyOperation,
  RenderedFeature,
  TagRenderOptions,
} from "./tag-statements.ts";

export { accessPolicies } from "./tag-statements.ts";

export {
  FUNCTION_CALLERS,
  functionCounts,
  listAccessPolicies,
  listActions,
  listFunctions,
  listOperations,
} from "./listings.ts";

export type {
  AccessPolicyListing,
  ActionKeySource,
  ActionKind,
  ActionListing,
  FunctionCaller,
  FunctionListing,
  TaggedComment,
} from "./listings.ts";

export {
  keysetPredicate,
  listBody,
  listDeclare,
  listOrder,
  LIST_TOTAL_CAP,
} from "./list-template.ts";

export type { ListSortKey, ListTemplateOptions } from "./list-template.ts";

export { declareRead, getArgSource, getArgSqlType } from "./reads.ts";

export type {
  BlockSqlRead,
  BlockSqlReadArg,
  BlockSqlReadArgType,
} from "./reads.ts";

export {
  type AutoEmbeddingConfig,
  renderAutoEmbedding,
} from "./auto-embeddings.ts";

export {
  CACHE_NOTIFY_BEARER_SECRET,
  CACHE_NOTIFY_URL_SECRET,
  cacheInvalidationSql,
  type CacheInvalidationSqlOptions,
} from "./cache-notify.ts";

export { policyOf, policySnapshot } from "./modules/approvals-policies.ts";
