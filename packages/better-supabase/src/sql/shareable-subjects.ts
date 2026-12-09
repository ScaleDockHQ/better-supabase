import type { SubjectsConfig } from "../config/types/subjects.ts";
import type { EntityNames } from "../core/entity-naming.ts";
import type { RegisteredSubject } from "./subject-registry.ts";

import { subjectPermissionKey } from "../core/subject-permission.ts";
import { registeredSubjects } from "./subject-registry.ts";

/**
 * A subject type that opted in to per-record shares, and the key that shares
 * it.
 */
export interface ShareableSubject {
  readonly subject: RegisteredSubject;
  /** The tenant permission key `permissions.share` names. */
  readonly key: string;
  /**
   * The tenant key that changes the record, when it has one. A write share
   * needs the sharer to hold it too, so sharing never raises anyone's access.
   */
  readonly writeKey: string | undefined;
}

/**
 * The subjects that opt in to internal record shares: a tenant column and a
 * `permissions.share` key. Blocks set it on their entity declaration, apps on
 * `config.recordTypes.<type>.permissions.share`.
 */
export function shareableSubjects(
  subjects: SubjectsConfig,
  naming?: EntityNames,
): readonly ShareableSubject[] {
  return registeredSubjects(subjects, naming).flatMap((subject) => {
    const key = subjectPermissionKey(subject.config.permissions?.["share"]);

    return key === undefined || subject.tenant === undefined
      ? []
      : [
          {
            subject,
            key,
            writeKey: subjectPermissionKey(
              subject.config.permissions?.["write"],
            ),
          },
        ];
  });
}
