import type { BlockSqlLayout } from "../../sql/module-types.ts";
import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { moduleContext } from "../../sql/index.ts";
import { fieldSubjects } from "../../sql/modules/custom-fields-keyed.ts";
import { unguardedFieldTypes } from "../../sql/modules/custom-fields-write.ts";
import { generatorLayout } from "./module-files.ts";

export function unguardedFieldWrites(
  layout: BlockSqlLayout,
  installed: readonly string[],
  instances: readonly (readonly [string, string])[],
): FindingInput[] {
  return instances.flatMap(([instance, block]) => {
    if (block !== "custom-fields") {
      return [];
    }

    const ctx = moduleContext(
      block,
      layout,
      installed,
      instance === block ? undefined : instance,
    );

    let types: readonly string[];

    try {
      types = unguardedFieldTypes(ctx, fieldSubjects(ctx));
    } catch (error) {
      return [
        {
          message: `blocks.${instance} could not be rendered to read its field write checks: ${error instanceof Error ? error.message : String(error)}`,
          target: `blocks.${instance}.options.valueWrite`,
        },
      ];
    }

    return types.map((type): FindingInput => ({
      message: `set_field_value refuses every value on "${type}" records: recordTypes.${type}.permissions has no fields or write action${ctx.installed("subjects") ? "" : " the subjects block checks"}, and blocks.${instance}.options.valueWrite has no "${type}" or "*" entry. Map it to the key that lets a caller change the record, for example valueWrite: { ${type}: "${type}.update" }.`,
      target: `blocks.${instance}.options.valueWrite.${type}`,
    }));
  });
}

export const CUSTOM_FIELD_WRITE_RULES: readonly Rule[] = [
  {
    code: "BS742",
    severity: "warning",
    title: "Custom field values on a record type without a write check",
    description:
      'A custom-fields entry renders a record type whose field values no check covers: the type registers no `fields` or `write` action that `can_subject` checks (or the subjects block is not installed), and `options.valueWrite` maps neither the type nor `"*"`. `set_field_value`, `update_field_value` and `delete_field_value` refuse every user call on such records, because `custom_fields.manage` alone never lets a caller change values on a record they can\'t write. Add `permissions.fields` or `permissions.write` to the record type, or map the type to its write key in `blocks.custom-fields.options.valueWrite`.',
    check: async (context: DoctorContext) => {
      const instances = Object.entries(context.config.instances).map(
        ([name, instance]) => [name, instance.block] as const,
      );

      if (!instances.some(([, block]) => block === "custom-fields")) {
        return [];
      }

      return unguardedFieldWrites(
        await generatorLayout(context),
        context.config.blockNames,
        instances,
      );
    },
  },
];
