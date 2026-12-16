export {
  createDocumentLinks,
  type CopiedDocument,
  type DocumentClosure,
  type DocumentLine,
  type DocumentLink,
  type DocumentLinkKind,
  type DocumentLinkListOptions,
  type DocumentLinks,
  type DocumentLinksOptions,
  type DocumentRef,
  type DocumentTrace,
  type LineStatus,
  type LinkLineInput,
  type TraceDirection,
  type TracedDocument,
} from "./document-links.ts";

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

export { documentLinksBlock } from "./manifest.ts";

export { documentLinksEvents } from "./events.ts";

export type {
  DocumentClosureEventData,
  DocumentLinkEventData,
  DocumentLinksEvents,
} from "./events.ts";
