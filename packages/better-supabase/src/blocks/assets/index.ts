export {
  type Asset,
  type AssetAssignee,
  type AssetAssignment,
  type AssetDepreciation,
  type AssetDepreciationRun,
  type AssetDetail,
  type AssetInput,
  type AssetLineRef,
  type AssetLinks,
  type AssetLinkTarget,
  type AssetListOptions,
  type AssetLocation,
  type AssetLocationDetail,
  type AssetLocationInput,
  type AssetLocationPatch,
  type AssetLocationStep,
  type AssetOwnership,
  type AssetOwnershipPeriod,
  type AssetPatch,
  type Assets,
  type AssetsNear,
  type AssetsNearOptions,
  type AssetsOptions,
  type AssetStatus,
  createAssets,
  type DepreciationMethod,
  type GeoArea,
  type GeoPoint,
} from "./assets.ts";

export {
  tradingLifecycle,
  type TradingLifecycleOptions,
  type TradingLifecyclePreset,
} from "./trading-lifecycle.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
} from "../../core/block-hooks.ts";

export type {
  BlockHooks,
  BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport, RpcClient } from "../../core/block-transport.ts";

export { assetsBlock } from "./manifest.ts";

export { assetsBinding } from "./record-binding.ts";

export { assetsEvents } from "./events.ts";

export type {
  AssetAcknowledgedEventData,
  AssetDepreciatedEventData,
  AssetDisposedEventData,
  AssetEventData,
  AssetLocationEventData,
  AssetsEvents,
  AssetMergedEventData,
  AssetTransferredEventData,
} from "./events.ts";

export type {
  AssetLifecycleOption,
  AssetLinksOption,
  AssetOwnerAccessOption,
  AssetOwnerOption,
  AssetsSqlOptions,
} from "./options.ts";

export {
  checkGeoArea,
  checkGeoPoint,
  orientGeoArea,
  toGeoJson,
  type GeoJsonArea,
  type GeoJsonFeature,
  type GeoJsonFeatureCollection,
  type GeoJsonPlace,
  type GeoJsonPoint,
} from "../../core/geojson.ts";

export {
  type AssetVehicle,
  type AssetVehicleInput,
  type AssetVehicles,
  type VehicleReport,
  type VehicleReportInput,
  VEHICLE_REPORT_KINDS,
  VEHICLE_REPORT_STATUSES,
} from "./vehicles.ts";

export {
  type ApkStatus,
  apkStatus,
  type FakeVehicleRegistry,
  type FakeVehicleRegistryOptions,
  fakeVehicleRegistry,
  normalizePlate,
  ownerAt,
  type OwnershipPeriodLike,
  periodAt,
  type VehicleRecord,
  type VehicleRegistryPort,
  vehicleRegistryOf,
  type VehicleReportReceipt,
  type VehicleReportRequest,
} from "./vehicle-registry.ts";
