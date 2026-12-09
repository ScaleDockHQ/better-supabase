export {
  type AvatarUpload,
  type AvatarUploader,
  createProfiles,
  type Profile,
  type ProfileEmail,
  type Profiles,
  type ProfilesOptions,
} from "./profiles.ts";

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

export { profilesBlock } from "./manifest.ts";
