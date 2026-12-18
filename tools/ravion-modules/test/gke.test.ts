import assert from "node:assert/strict";
import { resolve } from "node:path";
import { describe, it } from "node:test";
import { compileDefinitionFile } from "../src/compiler.js";

const repoRoot = resolve(process.cwd(), "../..");

// Every input with this id, at any depth, including mapped inputs of a ref.
function inputsWithId(value: unknown, id: string): Record<string, unknown>[] {
  if (Array.isArray(value)) {
    return value.flatMap((item) => inputsWithId(item, id));
  }
  if (value === null || typeof value !== "object") {
    return [];
  }
  const record = value as Record<string, unknown>;
  const own = record.id === id ? [record] : [];
  return [...own, ...Object.values(record).flatMap((child) => inputsWithId(child, id))];
}

async function executionEnvironmentInputs(definitionPath: string): Promise<Record<string, unknown>[]> {
  const compiled = await compileDefinitionFile(resolve(repoRoot, definitionPath));
  return inputsWithId((compiled.module as Record<string, unknown>).inputs, "execution_environment_id");
}

describe("GKE execution environment", () => {
  it("lets the cluster override it in its Terraform settings, with no default", async () => {
    const inputs = await executionEnvironmentInputs("compute/gke/rvn-gke-cluster-definition.yml");
    assert.equal(inputs.length, 1);
    assert.equal(inputs[0].default, undefined);
  });

  // Add-on runs call the cluster's API, so they run where the cluster's runs do
  // unless the add-ons module chooses otherwise.
  it("defaults the add-ons to the cluster's execution environment", async () => {
    const inputs = await executionEnvironmentInputs("compute/gke/addons/rvn-gke-addons-definition.yml");
    assert.equal(inputs.length, 1);
    assert.equal(inputs[0].default, "<< ref.input.execution_environment_id >>");
  });
});
