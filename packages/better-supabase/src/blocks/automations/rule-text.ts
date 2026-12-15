import type {
  FilterDateValue,
  FilterNode,
  FilterQuery,
  FilterRule,
} from "../../list/filter-query.ts";
import type { RuleAction, RuleInput } from "./automations.ts";
import type { RuleField } from "./fields.ts";

import { parseCsv } from "../../core/csv.ts";
import { parseDateToken } from "../../list/filter-query.ts";
import { checkRuleConditions } from "./fields.ts";

/** A rule text or CSV row that could not be read, with where it went wrong. */
export class RuleTextError extends TypeError {
  /** The character offset in the rule text. */
  readonly offset: number;

  constructor(message: string, offset: number) {
    super(`${message} at ${String(offset)}`);
    this.name = "RuleTextError";
    this.offset = offset;
  }
}

/** A rule read from `IF ... THEN ...` text. */
export interface ParsedRuleText {
  readonly conditions: FilterQuery;
  readonly actions: readonly RuleAction[];
}

type Token =
  | { readonly kind: "word"; readonly text: string; readonly at: number }
  | { readonly kind: "string"; readonly text: string; readonly at: number }
  | { readonly kind: "symbol"; readonly text: string; readonly at: number }
  | { readonly kind: "end"; readonly text: ""; readonly at: number };

const SYMBOLS = ["!=", ">=", "<=", "=", ">", "<", "(", ")", ","];

const WORD = /[\p{L}\p{N}_.:*@+-]/u;

function tokenize(text: string): Token[] {
  const tokens: Token[] = [];
  let at = 0;

  while (at < text.length) {
    const char = text.charAt(at);

    if (/\s/u.test(char)) {
      at += 1;
      continue;
    }

    if (char === '"' || char === "'") {
      const close = text.indexOf(char, at + 1);

      if (close === -1) {
        throw new RuleTextError("Unclosed quote", at);
      }

      tokens.push({ kind: "string", text: text.slice(at + 1, close), at });
      at = close + 1;
      continue;
    }

    const from = at;
    const symbol = SYMBOLS.find((entry) => text.startsWith(entry, from));

    if (symbol !== undefined) {
      tokens.push({ kind: "symbol", text: symbol, at });
      at += symbol.length;
      continue;
    }

    if (!WORD.test(char)) {
      throw new RuleTextError(`Unexpected "${char}"`, at);
    }

    const start = at;

    while (at < text.length && WORD.test(text.charAt(at))) {
      at += 1;
    }

    tokens.push({ kind: "word", text: text.slice(start, at), at: start });
  }

  tokens.push({ kind: "end", text: "", at: text.length });

  return tokens;
}

type Scalar = string | number | boolean;

interface Comparison {
  readonly field: RuleField;
  readonly operator: string;
  readonly values: readonly Scalar[];
  readonly at: number;
}

const NUMBER = /^-?\d+(?:\.\d+)?$/u;

const ORDER: Readonly<Record<string, readonly [string, string]>> = {
  ">": ["gt", "is_after"],
  ">=": ["gte", "is_on_or_after"],
  "<": ["lt", "is_before"],
  "<=": ["lte", "is_on_or_before"],
};

/** The filter operator a comparison maps to for its field's type. */
function operatorFor(comparison: Comparison): string {
  const { field, operator, at } = comparison;
  const type = field.type;
  const multi = type === "multiselect";
  const choice = type === "select" || type === "relation";

  const refuse = (): never => {
    throw new RuleTextError(
      `"${operator}" does not apply to ${type} field ${field.id}`,
      at,
    );
  };

  switch (operator) {
    case "=": {
      return type === "number" ? "eq" : multi ? refuse() : "is";
    }

    case "!=": {
      return type === "number" ? "neq" : multi ? refuse() : "is_not";
    }

    case ">":
    case ">=":
    case "<":
    case "<=": {
      const [number, date] = ORDER[operator] ?? ["", ""];

      return type === "number" ? number : type === "date" ? date : refuse();
    }

    case "in": {
      return choice ? "is_any_of" : multi ? "has_any_of" : refuse();
    }

    case "not in": {
      return choice ? "is_none_of" : multi ? "has_none_of" : refuse();
    }

    case "has all": {
      return multi ? "has_all_of" : refuse();
    }

    case "between":
    case "not between": {
      return type === "number" || type === "date"
        ? operator.replace(" ", "_")
        : refuse();
    }

    case "contains":
    case "not contains":
    case "starts with":
    case "ends with": {
      return type === "text" ? operator.replace(" ", "_") : refuse();
    }

    case "is empty": {
      return "empty";
    }

    case "is not empty": {
      return "not_empty";
    }

    default: {
      return refuse();
    }
  }
}

/** A scalar for the field's type: a number, a boolean or a date value. */
function valueFor(field: RuleField, value: Scalar, at: number): unknown {
  switch (field.type) {
    case "number": {
      if (typeof value !== "number") {
        throw new RuleTextError(`${field.id} needs a number`, at);
      }

      return value;
    }

    case "boolean": {
      if (typeof value !== "boolean") {
        throw new RuleTextError(`${field.id} needs true or false`, at);
      }

      return value;
    }

    case "date": {
      const text = String(value);
      const token = parseDateToken(text);

      if (token !== undefined) {
        return token;
      }

      if (!/^\d{4}-\d{2}-\d{2}$/u.test(text)) {
        throw new RuleTextError(`${field.id} needs a yyyy-MM-dd date`, at);
      }

      return { date: text } satisfies FilterDateValue;
    }

    case "text":
    case "select":
    case "multiselect":
    case "relation": {
      return String(value);
    }

    default: {
      const never: never = field.type;

      throw new RuleTextError(`Unknown field type ${String(never)}`, at);
    }
  }
}

/**
 * A `matches` pattern as a filter operator: `INV-*` starts with, `*-NL` ends
 * with, `*late*` contains and a pattern without `*` is equal. Any other `*` has
 * no portable form and is refused.
 */
function patternRule(text: string, at: number): [string, string] {
  const inner = text.replaceAll(/^\*|\*$/gu, "");

  if (inner === "" || inner.includes("*")) {
    throw new RuleTextError(`Pattern "${text}" is not supported`, at);
  }

  const leading = text.startsWith("*");
  const trailing = text.endsWith("*") && text.length > 1;

  if (leading && trailing) {
    return ["contains", inner];
  }

  if (leading) {
    return ["ends_with", inner];
  }

  return trailing ? ["starts_with", inner] : ["is", inner];
}

class Parser {
  readonly #tokens: Token[];
  readonly #fields: ReadonlyMap<string, RuleField>;
  #index = 0;
  #ids = 0;

  constructor(text: string, fields: readonly RuleField[]) {
    this.#tokens = tokenize(text);
    this.#fields = new Map(fields.map((field) => [field.id, field]));
  }

  get #current(): Token {
    // SAFETY: the token list always ends with an `end` token.
    return this.#tokens[this.#index]!;
  }

  #keyword(...words: string[]): boolean {
    const start = this.#index;

    for (const word of words) {
      const token = this.#current;

      if (token.kind !== "word" || token.text.toLowerCase() !== word) {
        this.#index = start;

        return false;
      }

      this.#index += 1;
    }

    return true;
  }

  #symbol(text: string): boolean {
    if (this.#current.kind === "symbol" && this.#current.text === text) {
      this.#index += 1;

      return true;
    }

    return false;
  }

  #expect(found: boolean, what: string): void {
    if (!found) {
      throw new RuleTextError(`Expected ${what}`, this.#current.at);
    }
  }

  #id(): string {
    this.#ids += 1;

    return `n${String(this.#ids)}`;
  }

  rule(): ParsedRuleText {
    this.#expect(this.#keyword("if"), "IF");

    const condition = this.#or();

    this.#expect(this.#keyword("then"), "THEN");

    const actions = [this.#action()];

    while (this.#symbol(",") || this.#keyword("and")) {
      actions.push(this.#action());
    }

    this.#expect(this.#current.kind === "end", "the end of the rule");

    const conditions: FilterQuery =
      condition.type === "group"
        ? { ...condition, id: "root" }
        : { id: "root", type: "group", combinator: "and", rules: [condition] };

    return { conditions, actions };
  }

  #group(combinator: "and" | "or", rules: FilterNode[]): FilterNode {
    const [first] = rules;

    return rules.length === 1 && first !== undefined
      ? first
      : { id: this.#id(), type: "group", combinator, rules };
  }

  #or(): FilterNode {
    const rules = [this.#and()];

    while (this.#keyword("or")) {
      rules.push(this.#and());
    }

    return this.#group("or", rules);
  }

  #and(): FilterNode {
    const rules = [this.#not()];

    while (this.#keyword("and")) {
      rules.push(this.#not());
    }

    return this.#group("and", rules);
  }

  #not(): FilterNode {
    if (this.#keyword("not")) {
      return negate(this.#not());
    }

    if (this.#symbol("(")) {
      const inner = this.#or();

      this.#expect(this.#symbol(")"), ")");

      return inner;
    }

    return this.#comparison();
  }

  #scalar(): Scalar {
    const token = this.#current;

    if (token.kind === "string") {
      this.#index += 1;

      return token.text;
    }

    if (token.kind !== "word") {
      throw new RuleTextError("Expected a value", token.at);
    }

    this.#index += 1;

    const lower = token.text.toLowerCase();

    if (lower === "true" || lower === "false") {
      return lower === "true";
    }

    return NUMBER.test(token.text) ? Number(token.text) : token.text;
  }

  #list(): Scalar[] {
    this.#expect(this.#symbol("("), "( before the list");

    const values = [this.#scalar()];

    while (this.#symbol(",")) {
      values.push(this.#scalar());
    }

    this.#expect(this.#symbol(")"), ") after the list");

    return values;
  }

  #operator(): string {
    if (this.#current.kind === "symbol") {
      const { text } = this.#current;

      if (ORDER[text] !== undefined || text === "=" || text === "!=") {
        this.#index += 1;

        return text;
      }
    }

    const phrases = [
      ["is", "not", "empty"],
      ["is", "empty"],
      ["not", "in"],
      ["not", "between"],
      ["not", "contains"],
      ["has", "all"],
      ["starts", "with"],
      ["ends", "with"],
      ["in"],
      ["between"],
      ["contains"],
      ["matches"],
    ];

    for (const phrase of phrases) {
      if (this.#keyword(...phrase)) {
        return phrase.join(" ");
      }
    }

    throw new RuleTextError("Expected an operator", this.#current.at);
  }

  #comparison(): FilterRule {
    const token = this.#current;

    if (token.kind !== "word") {
      throw new RuleTextError("Expected a field", token.at);
    }

    const field = this.#fields.get(token.text);

    if (field === undefined) {
      throw new RuleTextError(`Unknown field ${token.text}`, token.at);
    }

    this.#index += 1;

    const at = this.#current.at;
    const operator = this.#operator();

    if (operator === "matches") {
      if (field.type !== "text") {
        throw new RuleTextError(`matches needs a text field`, at);
      }

      const [mapped, value] = patternRule(String(this.#scalar()), at);

      return this.#rule(field, mapped, value);
    }

    if (operator === "is empty" || operator === "is not empty") {
      return this.#rule(
        field,
        operatorFor({ field, operator, values: [], at }),
      );
    }

    let values: Scalar[];

    if (operator === "between" || operator === "not between") {
      const from = this.#scalar();

      this.#expect(this.#keyword("and"), "AND in between");
      values = [from, this.#scalar()];
    } else if (["in", "not in", "has all"].includes(operator)) {
      values = this.#list();
    } else {
      values = [this.#scalar()];
    }

    const mapped = operatorFor({ field, operator, values, at });
    const converted = values.map((value) => valueFor(field, value, at));

    return this.#rule(
      field,
      mapped,
      converted.length === 1 && !["in", "not in", "has all"].includes(operator)
        ? converted[0]
        : converted,
    );
  }

  #rule(field: RuleField, operator: string, value?: unknown): FilterRule {
    return {
      id: this.#id(),
      type: "rule",
      path: field.id.split("."),
      operator,
      ...(value === undefined ? {} : { value }),
    };
  }

  #action(): RuleAction {
    const token = this.#current;

    if (token.kind !== "word") {
      throw new RuleTextError("Expected an action", token.at);
    }

    this.#index += 1;

    if (!this.#symbol("(")) {
      return { kind: token.text };
    }

    const config: Record<string, Scalar> = {};

    if (!this.#symbol(")")) {
      do {
        const key = this.#current;

        this.#expect(key.kind === "word", "a setting name");
        this.#index += 1;
        this.#expect(this.#symbol("="), "= after the setting name");
        config[key.text] = this.#scalar();
      } while (this.#symbol(","));

      this.#expect(this.#symbol(")"), ") after the settings");
    }

    return { kind: token.text, config };
  }
}

/** A node with NOT applied: rules flip `negated`, groups by De Morgan. */
function negate(node: FilterNode): FilterNode {
  if (node.type === "rule") {
    const { negated: _negated, ...rest } = node;

    return node.negated === true ? rest : { ...rest, negated: true };
  }

  return {
    ...node,
    combinator: node.combinator === "and" ? "or" : "and",
    rules: node.rules.map(negate),
  };
}

/**
 * Reads one rule written as `IF <conditions> THEN <actions>` into the condition
 * tree and actions the automations block stores. Conditions combine with AND,
 * OR, NOT and parentheses; a comparison is `<field> <operator> <value>` with
 * `=`, `!=`, `>`, `>=`, `<`, `<=`, `in (...)`, `not in (...)`, `has all (...)`,
 * `between a and b`, `contains`, `starts with`, `ends with`, `matches "INV-*"`
 * and `is empty`. Actions are `kind` or `kind(key=value, ...)`, separated by
 * commas. The same grammar serves every subject type: the fields decide which
 * operators apply. Throws a `RuleTextError` with the offset, also when the tree
 * breaks a field's operators or the rule limits.
 */
export function parseRuleText(
  text: string,
  fields: readonly RuleField[],
): ParsedRuleText {
  const parsed = new Parser(text, fields).rule();
  const [issue] = checkRuleConditions(parsed.conditions, fields);

  if (issue !== undefined) {
    throw new RuleTextError(issue.message, 0);
  }

  return parsed;
}

/** One CSV row that could not become a rule. */
export interface RuleCsvIssue {
  /** The row's line, counting the header as 1. */
  readonly row: number;
  readonly message: string;
}

export interface RuleCsvImport {
  readonly rules: readonly RuleInput[];
  readonly issues: readonly RuleCsvIssue[];
}

export interface RuleCsvOptions {
  /** One character between fields. Default `,`. */
  readonly delimiter?: string;
}

const COLUMNS = ["name", "subject_type", "trigger", "rule"] as const;

const ENABLED = new Set(["true", "yes", "1"]);

/**
 * Reads rules from CSV with the columns `name`, `subject_type`, `trigger` and
 * `rule` (the `IF ... THEN ...` text), and optional `description` and
 * `enabled`. `fieldsOf` gives the fields of a subject type. Each row becomes a
 * `RuleInput` for `upsert`, or an issue with its line; one bad row never drops
 * the others. A missing required column throws.
 */
export function importRulesCsv(
  csv: string,
  fieldsOf: (subjectType: string) => readonly RuleField[] | undefined,
  options: RuleCsvOptions = {},
): RuleCsvImport {
  const [header = [], ...rows] = parseCsv(csv, {
    ...(options.delimiter === undefined
      ? {}
      : { delimiter: options.delimiter }),
  });

  const columns = header.map((name) => name.trim().toLowerCase());
  const missing = COLUMNS.filter((name) => !columns.includes(name));

  if (missing.length > 0) {
    throw new TypeError(`rule CSV lacks the columns ${missing.join(", ")}`);
  }

  const rules: RuleInput[] = [];
  const issues: RuleCsvIssue[] = [];

  for (const [index, cells] of rows.entries()) {
    const row = index + 2;

    const cell = (name: string): string =>
      cells[columns.indexOf(name)]?.trim() ?? "";

    if (cells.every((value) => value.trim() === "")) {
      continue;
    }

    const subjectType = cell("subject_type");
    const fields = fieldsOf(subjectType);

    if (fields === undefined) {
      issues.push({ row, message: `Unknown subject type "${subjectType}"` });
      continue;
    }

    if (cell("name") === "" || cell("trigger") === "") {
      issues.push({ row, message: "A rule needs a name and a trigger" });
      continue;
    }

    try {
      const { conditions, actions } = parseRuleText(cell("rule"), fields);
      const description = cell("description");

      rules.push({
        name: cell("name"),
        subjectType,
        trigger: cell("trigger"),
        conditions,
        actions,
        enabled: ENABLED.has(cell("enabled").toLowerCase()),
        ...(description === "" ? {} : { description }),
      });
    } catch (error) {
      issues.push({
        row,
        message: error instanceof Error ? error.message : String(error),
      });
    }
  }

  return { rules, issues };
}
