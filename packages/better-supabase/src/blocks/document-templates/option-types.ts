// Types of the document-templates block options, in their own file so the
// options registry reaches no SQL builder.

/** What a variable holds. `money` is a bigint in minor units, as text. */
export type DocumentVariableType =
  | "string"
  | "number"
  | "boolean"
  | "money"
  | "date"
  | "object"
  | "list";
