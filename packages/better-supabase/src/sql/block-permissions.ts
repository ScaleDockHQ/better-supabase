/** Scope where a block permission operation checks its key. */
export type BlockPermissionScope = "tenant" | "platform";

/** One permission operation owned by a SQL block module. */
export interface BlockPermissionOperation {
  readonly key: string;
  readonly scope: BlockPermissionScope;
}

/**
 * Co-located block metadata for permission operations, scopes, default role
 * grants and SQL registry registration. `scripts/build-block-permissions.ts`
 * reads `src/sql/modules/*-meta.ts` declarations to emit the generated
 * permission and registry tables.
 */
export interface BlockPermissionDeclaration<
  M extends string = string,
  Ops extends Readonly<Record<string, BlockPermissionOperation>> = Readonly<
    Record<string, BlockPermissionOperation>
  >,
> {
  readonly module: M;
  readonly sqlExport: string;
  readonly sqlImport: string;
  readonly operations: Ops;
  readonly defaultRoles: Readonly<Record<string, readonly string[]>>;
}

/**
 * Declares a block's owned permission operations, scopes, default role grants
 * and SQL export.
 */
export function defineBlockPermissions<
  const M extends string,
  const Ops extends Readonly<Record<string, BlockPermissionOperation>>,
>(
  declaration: BlockPermissionDeclaration<M, Ops>,
): BlockPermissionDeclaration<M, Ops> {
  return declaration;
}
