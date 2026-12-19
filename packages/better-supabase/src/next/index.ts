// oxlint-disable-next-line import/no-unassigned-import -- the mark records when module evaluation starts, so it must run before the other imports
import "./cold-start-mark.ts";

export { createNext, createNextActions } from "./create.ts";

export type { GateUser } from "./user.ts";

export { postAuthPath } from "./sign-in.ts";

export {
  invalidateAll,
  nextCache,
  sessionIdTag,
  sessionTag,
  supportTag,
} from "./cache.ts";

export {
  authzVersionOf,
  isSessionSnapshot,
  issuedAtOf,
  sessionCacheKey,
} from "../auth/snapshot.ts";

export type { SessionSnapshot } from "../auth/snapshot.ts";

export {
  safeRedirectPath,
  type AuthorizeUrlParams,
  type EmailOtpType,
  type ExistingAccount,
  type SignOutScope,
} from "../auth/sign-in.ts";

export {
  recordListServer,
  type RecordListServer,
  type RecordListView,
  type RecordLoadOptions,
  type RecordServer,
  type RecordServerActions,
  type RecordServerContext,
  type RecordTimelineOptions,
  type RecordView,
} from "./record.ts";

export {
  invalidateBinding,
  recordTag,
  bindingTag,
  type RecordTagOptions,
} from "./records.ts";

export { requireAal, shouldCheckSession, STATS_URL_HEADER } from "./support.ts";

export { tagFor, type TagOptions } from "../core/tags.ts";

export {
  defineTags,
  type TableTagEntry,
  type TableTagFunctions,
} from "./tag-functions.ts";

export type {
  NextResourceHandler,
  NextResourceRoutes,
  NextResourcesOptions,
} from "./resources.ts";

export type {
  ActionParams,
  ResourceAction,
  ResourceContext,
  ResourceHooks,
  ResourceRouteOptions,
} from "../server/resource-types.ts";

export { defineAction } from "../server/resource-execute.ts";

export type { ResourceMap } from "../server/resources.ts";

export type {
  Access,
  ActionMapper,
  ActionOptions,
  BlockActionParams,
  BetterNext,
  CurrentUser,
  CurrentUserOptions,
  SignedInCurrentUser,
  CacheScope,
  CacheShare,
  CachedContext,
  CachedLife,
  CachedStage,
  CachedOptions,
  ExchangeCodeParams,
  EmailRedirect,
  DurableCachedFunction,
  DurableCachedOptions,
  DurableCachedServed,
  NextDurableCacheOptions,
  VerifySessionOptions,
  MfaVerification,
  NextCacheOptions,
  NextDebugOptions,
  NextOptions,
  AuthScope,
  NextRootParams,
  NextActions,
  NextTenants,
  ScopeCallOptions,
  TenantRecord,
  TenantRef,
  TenantScope,
  PrivateCachedOptions,
  PublicCachedOptions,
  SessionHandle,
  RemoteCacheKey,
  RemoteCachedOptions,
  RemoteOptions,
  SignInWithOAuthParams,
  ProxyOptions,
  RequireAalOptions,
  RequireOptions,
  ResendParams,
  ResetPasswordParams,
  RouteOptions,
  RouteSectionOutput,
  ScopeOptions,
  SignedIn,
  SignInCredentials,
  SignInOptions,
  SignInWithOtpParams,
  SignOutParams,
  SignUpParams,
  SupportStarted,
  TypedRouteInput,
  TypedRouteOptions,
  VerifyOtpParams,
} from "./types.ts";

export type { RouteInputSchemas, RouteProblemMapper } from "./typed-route.ts";

export type { ActionPermissionScope } from "./action-permission.ts";

export type {
  ActionResult,
  AuthorizedContext,
  AuthorizeOptions,
  ResourceLoaderContext,
} from "../server/kit.ts";

export { REQUEST_ID_HEADER, type DbBudget } from "./collector.ts";

export type { DbStats } from "../core/stats.ts";

export type { LiveCountSeed } from "../realtime/live.ts";

export type { AuthKind, GuardOptions } from "../server/respond.ts";

export type { AuthSession } from "../auth/view.ts";

export type { SupportView } from "../auth/support-view.ts";

export type { Aal, AmrEntry } from "../auth/mfa.ts";

export type { Impersonator } from "../auth/impersonation.ts";

export { SUPPORT_UNAVAILABLE_DIGEST, supportOf } from "../auth/support-view.ts";

export { permissionsOf, tenantOf, toSession } from "../auth/view.ts";

export type { PermissionsOfOptions } from "../auth/view.ts";

export type {
  ActiveSupport,
  SupportOptions,
  SupportPolicy,
  SupportSessions,
  SupportStartRequest,
} from "../server/support.ts";

export { supportSessions, SupportUnavailableError } from "../server/support.ts";

export type { MembershipClaim } from "../auth/entitlements.ts";

export { toNextAction } from "./bridge.ts";

export {
  NextActionRejected,
  parseSetCookie,
  toNextRoute,
} from "../bridges/next.ts";

export type {
  NextCookieWrite,
  NextRouteContext,
  NextRouteHandler,
  ToNextActionOptions,
  ToNextRouteOptions,
} from "../bridges/next.ts";

export { operationRoute } from "./operation.ts";

export type {
  OperationRouteHandler,
  OperationRouteOptions,
  OperationRouteParams,
} from "./operation.ts";
