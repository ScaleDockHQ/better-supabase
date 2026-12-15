import { describe, expect, it } from "vitest";

import {
  defineRuleFields,
  evaluateRule,
} from "../../../src/blocks/automations/index.ts";
import {
  importRulesCsv,
  parseRuleText,
  RuleTextError,
} from "../../../src/blocks/automations/rule-text.ts";

const { fields } = defineRuleFields("invoice", {
  status: { type: "select", options: ["draft", "sent", "late"] },
  amount: { type: "number", nullable: false },
  number: { type: "text" },
  labels: { type: "multiselect", options: ["vip", "public"] },
  dueDate: { type: "date" },
  paid: { type: "boolean" },
});

const matches = (text: string, record: Record<string, unknown>): boolean =>
  evaluateRule(parseRuleText(text, fields), record, fields).matched;

describe("parseRuleText", () => {
  it("reads AND, OR and parentheses with operator precedence", () => {
    const rule =
      'IF status in (sent, late) AND (amount > 1000 OR labels has all (vip)) THEN notify(channel="finance"), tasks.create';

    const parsed = parseRuleText(rule, fields);

    expect(parsed.actions).toStrictEqual([
      { kind: "notify", config: { channel: "finance" } },
      { kind: "tasks.create" },
    ]);
    expect(parsed.conditions).toMatchObject({
      id: "root",
      combinator: "and",
      rules: [
        { path: ["status"], operator: "is_any_of", value: ["sent", "late"] },
        { type: "group", combinator: "or" },
      ],
    });

    expect(matches(rule, { status: "late", amount: 5000, labels: [] })).toBe(
      true,
    );
    expect(matches(rule, { status: "late", amount: 10, labels: ["vip"] })).toBe(
      true,
    );
    expect(matches(rule, { status: "draft", amount: 5000, labels: [] })).toBe(
      false,
    );
  });

  it("maps not in, between, dates, booleans and emptiness", () => {
    const rule =
      "if status not in (draft) and amount between 10 and 20 and dueDate < 2027-01-01 and paid = false and number is not empty then notify";

    expect(
      matches(rule, {
        status: "sent",
        amount: 15,
        dueDate: "2026-12-01",
        paid: false,
        number: "INV-1",
      }),
    ).toBe(true);
    expect(
      matches(rule, {
        status: "sent",
        amount: 25,
        dueDate: "2026-12-01",
        paid: false,
        number: "INV-1",
      }),
    ).toBe(false);
  });

  it("turns a matches pattern into a portable text operator", () => {
    const operatorOf = (pattern: string) =>
      parseRuleText(`IF number matches "${pattern}" THEN notify`, fields)
        .conditions.rules[0];

    expect(operatorOf("INV-*")).toMatchObject({
      operator: "starts_with",
      value: "INV-",
    });
    expect(operatorOf("*-NL")).toMatchObject({
      operator: "ends_with",
      value: "-NL",
    });
    expect(operatorOf("*late*")).toMatchObject({
      operator: "contains",
      value: "late",
    });
    expect(operatorOf("INV-1")).toMatchObject({
      operator: "is",
      value: "INV-1",
    });
    expect(() => operatorOf("IN*V*")).toThrow('Pattern "IN*V*"');
  });

  it("applies NOT to rules and to groups by De Morgan", () => {
    const rule = "IF NOT (status = draft OR amount < 100) THEN notify";

    expect(parseRuleText(rule, fields).conditions).toMatchObject({
      combinator: "and",
      rules: [{ negated: true }, { negated: true }],
    });
    expect(matches(rule, { status: "sent", amount: 500 })).toBe(true);
    expect(matches(rule, { status: "draft", amount: 500 })).toBe(false);
    expect(
      parseRuleText("IF NOT NOT paid = true THEN notify", fields).conditions
        .rules[0],
    ).not.toHaveProperty("negated");
  });

  it("refuses unknown fields, wrong operators and bad values with an offset", () => {
    expect(() => parseRuleText("IF colour = red THEN x", fields)).toThrow(
      "Unknown field colour at 3",
    );
    expect(() => parseRuleText("IF amount contains 1 THEN x", fields)).toThrow(
      '"contains" does not apply to number field amount',
    );
    expect(() => parseRuleText("IF amount = ten THEN x", fields)).toThrow(
      "amount needs a number",
    );
    expect(() => parseRuleText("IF dueDate = soon THEN x", fields)).toThrow(
      "dueDate needs a yyyy-MM-dd date",
    );
    expect(() => parseRuleText("IF paid = 1 THEN x", fields)).toThrow(
      "paid needs true or false",
    );
    expect(() => parseRuleText("IF number = 'open THEN x", fields)).toThrow(
      "Unclosed quote at 12",
    );
    expect(() => parseRuleText("status = sent THEN x", fields)).toThrow(
      "Expected IF at 0",
    );
    expect(() => parseRuleText("IF status = sent", fields)).toThrow(
      "Expected THEN",
    );
    expect(() => parseRuleText("IF status ~ sent THEN x", fields)).toThrow(
      'Unexpected "~"',
    );
    expect(() => parseRuleText("IF status = sent THEN x y", fields)).toThrow(
      "Expected the end of the rule",
    );
    expect(() => parseRuleText("IF status = sent THEN x", fields)).not.toThrow(
      RuleTextError,
    );
  });

  it("refuses operators outside their field types and broken syntax", () => {
    const refusals: readonly [string, string][] = [
      ["IF labels = vip THEN x", '"=" does not apply to multiselect'],
      ["IF labels != vip THEN x", '"!=" does not apply to multiselect'],
      ["IF number > 1 THEN x", '">" does not apply to text'],
      ["IF number in (a) THEN x", '"in" does not apply to text'],
      ["IF number not in (a) THEN x", '"not in" does not apply to text'],
      ["IF status has all (a) THEN x", '"has all" does not apply to select'],
      ["IF status between 1 and 2 THEN x", '"between" does not apply'],
      ["IF amount starts with 1 THEN x", '"starts with" does not apply'],
      ["IF amount matches '1*' THEN x", "matches needs a text field"],
      ["IF ( ) THEN x", "Expected a field"],
      ["IF status = , THEN x", "Expected a value"],
      ["IF status in sent THEN x", "Expected ( before the list"],
      ["IF status in (sent THEN x", "Expected ) after the list"],
      ["IF (status = sent THEN x", "Expected )"],
      ["IF amount between 1 2 THEN x", "Expected AND in between"],
      ["IF status = sent THEN (", "Expected an action"],
      ["IF status = sent THEN x(=1)", "Expected a setting name"],
      ["IF status = sent THEN x(a 1)", "Expected = after the setting name"],
      ["IF status = sent THEN x(a=1", "Expected ) after the settings"],
      ["IF status = sent AND x THEN y", "Unknown field x"],
      ["IF status = archived THEN x", "Must be one of: draft, sent, late"],
    ];

    for (const [rule, message] of refusals) {
      expect(() => parseRuleText(rule, fields)).toThrow(message);
    }
  });

  it("reads empty settings, quoted values and negative ranges", () => {
    const parsed = parseRuleText(
      "IF number = 'INV 1' AND amount not between -5 and 5.5 AND status is empty AND dueDate between 2027-01-01 and today THEN notify() and tasks.create(open=true, after=2)",
      fields,
    );

    expect(parsed.actions).toStrictEqual([
      { kind: "notify", config: {} },
      { kind: "tasks.create", config: { open: true, after: 2 } },
    ]);
    expect(parsed.conditions.rules).toMatchObject([
      { operator: "is", value: "INV 1" },
      { operator: "not_between", value: [-5, 5.5] },
      { operator: "empty" },
      { operator: "between" },
    ]);
    expect(parsed.conditions.rules[2]).not.toHaveProperty("value");
  });

  it("accepts relative date tokens", () => {
    expect(
      parseRuleText("IF dueDate <= today+7d THEN notify", fields).conditions
        .rules[0],
    ).toMatchObject({
      operator: "is_on_or_before",
      value: { relative: { unit: "day", offset: 7 } },
    });
  });
});

describe("importRulesCsv", () => {
  const fieldsOf = (subjectType: string) =>
    subjectType === "invoice" ? fields : undefined;

  it("reads each row into a rule and reports bad rows by line", () => {
    const csv = [
      "name,subject_type,trigger,rule,enabled,description",
      'Late,invoice,invoice.updated,"IF status = late THEN notify(channel=""ar"")",yes,Chase late invoices',
      "Bad,invoice,invoice.updated,IF colour = red THEN notify,,",
      "Other,quote,quote.sent,IF status = sent THEN notify,,",
      ",,,,,",
      "Nameless,invoice,,IF paid = true THEN notify,,",
    ].join("\n");

    const imported = importRulesCsv(csv, fieldsOf);

    expect(imported.rules).toHaveLength(1);
    expect(imported.rules[0]).toMatchObject({
      name: "Late",
      subjectType: "invoice",
      trigger: "invoice.updated",
      enabled: true,
      description: "Chase late invoices",
      actions: [{ kind: "notify", config: { channel: "ar" } }],
    });
    expect(imported.issues).toStrictEqual([
      { row: 3, message: "Unknown field colour at 3" },
      { row: 4, message: 'Unknown subject type "quote"' },
      { row: 6, message: "A rule needs a name and a trigger" },
    ]);
  });

  it("takes another delimiter and refuses a CSV without the rule columns", () => {
    const imported = importRulesCsv(
      "name;subject_type;trigger;rule\nPaid;invoice;invoice.paid;IF paid = true THEN notify",
      fieldsOf,
      { delimiter: ";" },
    );

    expect(imported.rules[0]).toMatchObject({ name: "Paid", enabled: false });
    expect(() => importRulesCsv("name,rule\nx,y", fieldsOf)).toThrow(
      "rule CSV lacks the columns subject_type, trigger",
    );
  });
});
