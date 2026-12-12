import type { BlockSqlContext } from "./context.ts";

import { sqlIdent, sqlString } from "../core/template.ts";
import { registeredIdMatches, registeredSubjects } from "./subject-registry.ts";

/**
 * SQL that is true when `type`/`id` (text expressions) names a record in
 * `config.recordTypes` that belongs to tenant `tenant` and that the caller can
 * read through `can_subject`. The tenant is compared in the tenant column's own
 * type, so an index on it serves the check and a malformed `tenant` matches
 * nothing. Types without a tenant column never match. The module must require
 * `subjects`.
 */
export function subjectInTenant(
  ctx: BlockSqlContext,
  type: string,
  id: string,
  tenant: string,
): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).filter(
    (subject) => subject.tenant !== undefined,
  );

  if (subjects.length === 0) {
    return "false";
  }

  const canSubject = ctx.of("subjects").fn("can_subject");

  return `(case ${type}
${subjects
  .map(
    (subject) =>
      `      when ${sqlString(subject.type)} then exists (select 1 from ${subject.qualified} s where ${registeredIdMatches(subject, id)} and s.${subject.tenant ?? ""} = better_supabase.try_column_type(${tenant}::text, (null::${subject.qualified}).${subject.tenant ?? ""}))`,
  )
  .join("\n")}
      else false
    end and ${canSubject}(${type}, ${id}, 'read'))`;
}

/**
 * SQL for the tenant (as text) of record `type`/`id` in `config.recordTypes`,
 * or null for an unknown record or type. Reads the table directly, so use it in
 * security definer code after checking the caller.
 */
export function subjectTenant(
  ctx: BlockSqlContext,
  type: string,
  id: string,
): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).filter(
    (subject) => subject.tenant !== undefined,
  );

  if (subjects.length === 0) {
    return "null::text";
  }

  return `(case ${type}
${subjects
  .map(
    (subject) =>
      `      when ${sqlString(subject.type)} then (select s.${subject.tenant ?? ""}::text from ${subject.qualified} s where ${registeredIdMatches(subject, id)})`,
  )
  .join("\n")}
      else null::text
    end)`;
}

/**
 * SQL for the title (as text) of record `type`/`id` in `config.recordTypes`,
 * from the entry's `title` column, or null for an unknown record or a type
 * without one. Reads the table directly, so check the caller first.
 */
export function subjectTitle(
  ctx: BlockSqlContext,
  type: string,
  id: string,
): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).filter(
    (subject) => subject.config.title !== undefined,
  );

  if (subjects.length === 0) {
    return "null::text";
  }

  return `(case ${type}
${subjects
  .map(
    (subject) =>
      `      when ${sqlString(subject.type)} then (select s.${sqlIdent(subject.config.title ?? "")}::text from ${subject.qualified} s where ${registeredIdMatches(subject, id)})`,
  )
  .join("\n")}
      else null::text
    end)`;
}
