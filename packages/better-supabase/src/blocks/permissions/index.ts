export {
  type Permissions,
  type AccessCallOptions,
  type CatalogRole,
  type PermissionExplanation,
  type PermissionOverride,
  type PermissionReason,
  type PermissionsOptions,
  createPermissions,
} from "./permissions.ts";

export type {
  RecordShare,
  RecordShareLevel,
  RecordShares,
  ShareRecordInput,
} from "./record-shares.ts";

export type { RecordShareEventData, RecordSharesEvents } from "./events.ts";

export { permissionsEvents } from "./events.ts";

export { permissionsBlock } from "./manifest.ts";

export { permissionsAuthorizer } from "./authorizer.ts";

export type {
  PermissionMap,
  PermissionsAuthorizerOptions,
} from "./authorizer.ts";

export { permissionsShareKey } from "./share-key.ts";

export type { PermissionsShareKeyOptions } from "./share-key.ts";

export {
  can,
  permissionFlags,
  type PermissionFlags,
  permissionMatches,
  type PermissionSet,
} from "./permissions-controller.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport } from "../../core/block-transport.ts";

export { batchPermissions, createPermissionsController } from "./client.ts";

export type {
  PermissionsActions,
  PermissionsController,
  PermissionsControllerOptions,
  PermissionSource,
  PermissionsSnapshot,
} from "./client.ts";
