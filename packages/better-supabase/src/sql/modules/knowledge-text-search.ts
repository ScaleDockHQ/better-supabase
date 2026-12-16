import type { BlockSqlContext } from "../context.ts";

const REGCONFIG = /^[a-z_]+$/;

/** `blocks.<name>.options.textSearch`: the text search configuration. */
export function textSearchConfig(ctx: BlockSqlContext): string {
  const config = ctx.text("textSearch", "simple");

  if (!REGCONFIG.test(config)) {
    throw new TypeError(
      `blocks.${ctx.module}.options.textSearch must be a text search configuration name, such as "english"`,
    );
  }

  return config;
}
