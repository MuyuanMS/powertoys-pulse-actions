import { readFileSync, writeFileSync } from "node:fs";
const root = new URL("../schemas/", import.meta.url);
const schema = JSON.parse(readFileSync(new URL("bug-update.schema.json", root), "utf8"));
schema.title = "PowerToys issue investigation v1";
schema.required = schema.required.filter(key => key !== "prototype");
schema.required.push("schema_version", "kind", "number", "revision", "previous_revision", "generated_at", "changes");
delete schema.properties.prototype;
Object.assign(schema.properties, {
  schema: { const: "powertoys-issue-investigation-v1" },
  schema_version: { const: 1 }, kind: { const: "issue_investigation" },
  number: { type: "integer", minimum: 1 }, revision: { type: "integer", minimum: 1 },
  previous_revision: { type: ["integer", "null"], minimum: 1 },
  generated_at: { type: "string", format: "date-time" },
  changes: { type: "object", additionalProperties: false, required: ["summary"],
    properties: { summary: { $ref: "#/definitions/text" },
      added: { $ref: "#/definitions/strings" }, reassessed: { $ref: "#/definitions/strings" },
      withdrawn: { $ref: "#/definitions/strings" } } },
});
schema.properties.coverage.required = schema.properties.coverage.required.filter(key => key !== "snapshot_sha256");
schema.properties.coverage.required.push("fingerprint");
schema.properties.coverage.properties.fingerprint = { $ref: "#/definitions/hash" };
const evidence = schema.properties.evidence.items;
evidence.properties.source_key = { $ref: "#/definitions/text" };
evidence.properties.locator = {
  type: "object", additionalProperties: false, required: ["location"],
  properties: { location: { $ref: "#/definitions/text" }, excerpt: { $ref: "#/definitions/text" },
    timestamp: { $ref: "#/definitions/text" }, sha256: { $ref: "#/definitions/hash" } },
};
const finding = schema.properties.investigation.properties.findings.items;
schema.properties.investigation.properties.plain_language_summary = {
  type: "string", minLength: 1, maxLength: 600, pattern: "\\S",
};
finding.required.push("status", "supports", "limitations");
Object.assign(finding.properties, {
  title: { type: "string", minLength: 1, maxLength: 120, pattern: "^[^\\r\\n]+$" },
  plain_language: { type: "string", minLength: 1, maxLength: 700, pattern: "\\S" },
  status: { enum: ["supported", "qualified", "withdrawn", "superseded"] },
  supports: { $ref: "#/definitions/text" }, limitations: { $ref: "#/definitions/text" },
});
const gap = schema.properties.investigation.properties.gaps.items;
gap.required.push("status");
gap.properties.status = { enum: ["unanswered", "partially_answered", "answered", "superseded"] };
const duplicate = schema.properties.investigation.properties.duplicates.items;
duplicate.properties.target = { type: "object", additionalProperties: false,
  required: ["number", "title", "state", "assignees", "source_updated_at"],
  properties: { number: { type: "integer", minimum: 1 }, title: { $ref: "#/definitions/text" },
    state: { enum: ["open", "closed"] }, assignees: { $ref: "#/definitions/strings" },
    source_updated_at: { type: "string", format: "date-time" } } };
duplicate.allOf = [{ if: { properties: { relation: { const: "confirmed" } }, required: ["relation"] },
  then: { required: ["target"] } }];
schema.definitions.duplicatePayload.properties.target_fingerprint = { $ref: "#/definitions/hash" };
schema.definitions.duplicatePayload.required.push("target_fingerprint");
writeFileSync(new URL("issue-investigation.schema.json", root), JSON.stringify(schema, null, 2) + "\n");
