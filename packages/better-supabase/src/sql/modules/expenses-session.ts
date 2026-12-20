import type { BlockSqlContext } from "../context.ts";

const FUNCTION =
  /create or replace function (\S+?)\([\s\S]*?\nas \$\$\n[\s\S]*?\n\$\$;/g;

const CHECK = `
  if not (select better_supabase.session_active()) then
    raise exception 'the session behind this token has ended' using errcode = '42501', hint = 'SESSION_REVOKED';
  end if;`;

const escape = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, "\\$&");

/**
 * With the sessions block and its policies on, every security definer PL/pgSQL
 * function of `sql` that users may call refuses a token whose session ended.
 * Such a function skips the restrictive `bsb_session_active` policy, so a
 * signed-out or banned user's token would otherwise reach it until it expires.
 */
export function withSessionCheck(ctx: BlockSqlContext, sql: string): string {
  if (
    !ctx.installed("sessions") ||
    !ctx.of("sessions").flag("policies", true)
  ) {
    return sql;
  }

  return sql.replaceAll(FUNCTION, (statement: string, name: string) => {
    const header = statement.slice(0, statement.indexOf("\nas $$\n"));

    const granted = new RegExp(
      `grant execute on function ${escape(name)}\\([^)]*\\) to authenticated`,
    ).test(sql);

    if (
      !granted ||
      !/\blanguage plpgsql\b/.test(header) ||
      !/\bsecurity definer\b/.test(header) ||
      /\breturns trigger\b/.test(header)
    ) {
      return statement;
    }

    const begin = /\nbegin\b/.exec(statement);

    if (begin === null) {
      return statement;
    }

    const at = begin.index + begin[0].length;

    return `${statement.slice(0, at)}${CHECK}${statement.slice(at)}`;
  });
}
