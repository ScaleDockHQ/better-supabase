import type { BlockSqlFile, BlockSqlLayout } from "../../../src/sql/index.ts";

import {
  moduleRenderStats,
  renderBlocks,
  setModuleRenderStore,
  SQL_MODULES,
} from "../../../src/sql/index.ts";

/** Every SQL module. */
export const names: string[] = Object.keys(SQL_MODULES);

/** The entries of the installed store. */
export const held = new Map<string, unknown>();

export const install = (salt = "test"): void => {
  setModuleRenderStore({
    salt,
    get: (key) => held.get(key),
    set: (key, entry) => void held.set(key, entry),
  });
};

export const counts = (): {
  hits: number;
  misses: number;
  uncacheable: number;
} => ({ ...moduleRenderStats });

/** The module renders a call served and made, as the change from before it. */
export function measured(run: () => void): { hits: number; misses: number } {
  const before = counts();
  run();
  const after = counts();

  return {
    hits: after.hits - before.hits,
    misses: after.misses - before.misses,
  };
}

export const plain = (layout: BlockSqlLayout): BlockSqlFile[] => {
  setModuleRenderStore(undefined);
  const files = renderBlocks(names, layout);
  install();

  return files;
};
