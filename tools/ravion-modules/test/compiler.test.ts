import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import {
  compileAllDefinitions,
  CompileError,
  compileDefinitionFile,
  findDefinitionFiles,
} from "../src/compiler.js";

const fixturesDir = join(process.cwd(), "test", "fixtures", "compile");
const repoRoot = resolve(process.cwd(), "../..");

describe("compiler", () => {
  it("compiles optional CloudFront static IP creation and reuse for CDN and static hosting", async () => {
    for (const path of ["cdn/cloudfront/rvn-cloudfront-definition.yml", "hosting/static_site/rvn-aws-static-definition.yml"]) {
      const { module } = await compileDefinitionFile(join(repoRoot, path));
      const inputs = getModuleInputs(module);
      const mode = findInput(inputs, "anycast_ip_list_mode");
      const count = findInput(inputs, "anycast_ip_count");
      const list = findInput(inputs, "anycast_ip_list_id");
      assert.equal(mode.default, "disabled");
      assert.deepEqual(getValueOptions(mode), ["disabled", "create", "existing"]);
      assert.equal(count.default, 3);
      assert.deepEqual(getValueOptions(count), [3, 21]);
      assert.deepEqual(count.show_when, { anycast_ip_list_mode: "create" });
      assert.deepEqual(list.show_when, { anycast_ip_list_mode: "existing" });
      assert.equal(list.required, true);
      assert.deepEqual(findInput(inputs, "price_class").show_when, { anycast_ip_list_mode: "disabled" });

      const evaluate = (key: string, input: Record<string, unknown>) => {
        const template = assertString(getTerraformVariable(module, key));
        return new Function("module", "nil", "return " + template.slice(3, -3))({ input }, null);
      };
      for (const input of [{}, { anycast_ip_list_mode: null }]) {
        assert.equal(evaluate("anycast_ip_list_mode", input), "disabled");
        assert.equal(evaluate("anycast_ip_list_id", input), null);
        assert.equal(evaluate("anycast_ip_count", input), 3);
        assert.equal(evaluate("price_class", input), "PriceClass_All");
      }
      assert.equal(evaluate("anycast_ip_list_id", { anycast_ip_list_mode: "disabled", anycast_ip_list_id: "stale-list" }), null);
      assert.equal(evaluate("anycast_ip_list_id", { anycast_ip_list_mode: "existing", anycast_ip_list_id: "shared-list" }), "shared-list");
      assert.equal(evaluate("anycast_ip_count", { anycast_ip_list_mode: "create" }), 3);
      assert.equal(evaluate("anycast_ip_count", { anycast_ip_list_mode: "create", anycast_ip_count: 21 }), 21);
      assert.equal(evaluate("price_class", { price_class: "PriceClass_200" }), "PriceClass_200");
      assert.match(assertString(module.readme), /AWS approval/);
      assert.match(assertString(module.readme), /\$0\.005/);
    }
  });

  it("exposes and documents Dockerfile start command overrides for every ECS service", async () => {
    for (const name of ["web", "worker", "nlb"]) {
      const { module } = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", `rvn-ecs-${name}-definition.yml`));
      const command = findInput(getModuleInputs(module), "image_start_command");
      assert.deepEqual(getBuildSourceShowWhen(command), ["dockerfile", "image_registry", "ecr"], name);
      assert.equal(command.type, "string_array");
      assert.deepEqual(command.default, []);
      assert.equal(command.required, false);
      const readme = assertString(module.readme);
      assert.match(readme, /For Dockerfile, Pull from image registry, and Managed ECR repository builds, use Start command/);
      assert.match(readme, /`CMD` without changing its `ENTRYPOINT`/);
      assert.match(readme, /image_start_command: \["npm", "run", "start:/);
      assert.match(readme, /For Railpack builds, use Railpack start command instead/);
    }
  });

  it("accepts only tags or SHA-256 digests for ECS image_ref deployment inputs", async () => {
    const valid = ["latest", "v1.46.0", "12345-railpack", "_tag", "Tag_1.2-3", "a".repeat(128), "sha256:" + "a1".repeat(32)];
    const invalid = [
      "inngest/inngest:v1.46.0", "inngest/inngest", "nginx:latest",
      "registry.example.com:5000/app:v1", "app@sha256:" + "a1".repeat(32),
      "https://registry.example.com/app:latest", "", " latest", "latest\n", "two tags",
      ".tag", "-tag", "a".repeat(129), "sha256:abc123", "sha256:" + "g".repeat(64),
    ];
    for (const name of ["nlb", "web", "worker"]) {
      const { module } = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", `rvn-ecs-${name}-definition.yml`));
      const imageRef = findInput(getDeployInputs(module), "image_ref");
      assert.ok(Array.isArray(imageRef.patterns), name + " must validate image_ref");
      assert.ok(imageRef.patterns.length > 0);
      const patterns = imageRef.patterns.map((value) => {
        const constraint = assertRecord(value, "image_ref pattern");
        assert.match(assertString(constraint.message), /tag or.*digest.*not a full image URI/i);
        return new RegExp(assertString(constraint.pattern));
      });
      for (const value of valid) {
        assert.ok(patterns.every((pattern) => pattern.test(value)), `${name} should accept ${JSON.stringify(value)}`);
      }
      for (const value of invalid) {
        assert.ok(patterns.some((pattern) => !pattern.test(value)), `${name} should reject ${JSON.stringify(value)}`);
      }
    }
  });

  it("enables security defaults for new module instances", async () => {
    const cases: [string, Record<string, unknown>][] = [
      ["compute/eks/addons/rvn-eks-addons-definition.yml", { public_alb_access_logs_enabled: true, private_alb_access_logs_enabled: true, public_nlb_access_logs_enabled: false, private_nlb_access_logs_enabled: false }],
      ["compute/ecs_cluster/rvn-ecs-cluster-definition.yml", { public_alb_access_logs_enabled: true, private_alb_access_logs_enabled: true, log_retention_days: 365, public_nlb_access_logs_enabled: false, private_nlb_access_logs_enabled: false }],
      ["networking/alb/rvn-aws-alb-definition.yml", { access_logs_enabled: true }],
      ["networking/vpc/rvn-aws-network-definition.yml", { flow_logs_enabled: true }],
      ["compute/lambda/rvn-lambda-definition.yml", { log_retention_days: 365 }],
      ["compute/ec2_service/rvn-ec2-service-definition.yml", { log_retention_in_days: 365 }],
      ["storage/s3/rvn-s3-definition.yml", { versioning_enabled: true, policy_templates: ["deny_insecure_transport"] }],
    ];
    for (const [path, defaults] of cases) {
      const { module } = await compileDefinitionFile(join(repoRoot, path));
      for (const [id, value] of Object.entries(defaults)) {
        assert.deepEqual(findInput(getModuleInputs(module), id).default, value, path + ":" + id);
        assert.equal(getTerraformVariable(module, id), "<< module.input." + id + (id === "policy_templates" ? " || []" : "") + " >>");
      }
    }
  });

  it("defaults database exports by engine without enabling general or audit logs", async () => {
    for (const [path, engine] of [
      ["database/rds/rvn-rds-definition.yml", "postgres"],
      ["database/aurora/rvn-aurora-definition.yml", "aurora-postgresql"],
    ]) {
      const { module } = await compileDefinitionFile(join(repoRoot, path));
      assert.equal(findInput(getModuleInputs(module), "enabled_cloudwatch_logs_exports").default, undefined);
      const value = assertString(getTerraformVariable(module, "enabled_cloudwatch_logs_exports"));
      assert.ok(value.startsWith("<< module.input.enabled_cloudwatch_logs_exports != nil ? module.input.enabled_cloudwatch_logs_exports : ("));
      assert.ok(value.includes('module.input.engine == "' + engine + '" ? ["postgresql"]'));
      assert.ok(value.includes('["error"] : []'));
      assert.doesNotMatch(value, /general|audit|slowquery|len\(/);
      const evaluate = new Function("module", "nil", "return " + value.slice(3, -3));
      for (const selectedEngine of ["postgres", "mysql", "mariadb", "aurora-postgresql", "aurora-mysql", "sqlserver-ex", "unknown"]) {
        const expected = selectedEngine === engine ? ["postgresql"]
          : (engine === "postgres" ? ["mysql", "mariadb"] : ["aurora-mysql"]).includes(selectedEngine) ? ["error"] : [];
        assert.deepEqual(evaluate({ input: { engine: selectedEngine } }, null), expected);
        assert.deepEqual(evaluate({ input: { engine: selectedEngine, enabled_cloudwatch_logs_exports: null } }, null), expected);
        assert.deepEqual(evaluate({ input: { engine: selectedEngine, enabled_cloudwatch_logs_exports: [] } }, null), []);
        assert.deepEqual(evaluate({ input: { engine: selectedEngine, enabled_cloudwatch_logs_exports: ["custom"] } }, null), ["custom"]);
      }
    }
  });

  it("compiles CloudFront with all methods allowed without changing caching", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "cdn", "cloudfront", "rvn-cloudfront-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    assert.equal(findInput(inputs, "allowed_methods").default, "all");
    assert.deepEqual(getValueOptions(findInput(inputs, "allowed_methods")), ["all", "read_options", "read"]);
    const behavior = assertRecord(getTerraformVariable(compiled.module, "default_cache_behavior"), "default_cache_behavior");
    assert.equal(
      behavior.allowed_methods,
      '<< module.input.allowed_methods == "all" ? ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"] : module.input.allowed_methods == "read_options" ? ["GET", "HEAD", "OPTIONS"] : ["GET", "HEAD"] >>',
    );
    assert.equal(behavior.cached_methods, undefined);
    assert.equal(findInput(inputs, "cache_policy").default, "origin_cache_control_accept");
    assert.ok(getValueOptions(findInput(inputs, "cache_policy")).includes("4cc15a8a-d715-48a4-82b8-cc0b614638fe"));
    assert.equal(
      behavior.cache_policy_id,
      '<< module.input.cache_policy == "custom" ? module.input.cache_policy_custom_id : module.input.cache_policy == "origin_cache_control_accept" ? nil : module.input.cache_policy >>',
    );
    assert.equal(
      getTerraformVariable(compiled.module, "accept_header_cache_key_enabled"),
      '<< module.input.cache_policy == "origin_cache_control_accept" >>',
    );

    const readme = compiled.module.readme;
    assert.ok(typeof readme === "string");
    assert.ok(
      readme.includes(
        "| Allowed methods | All methods | All HTTP methods reach the origin; only GET and HEAD responses can be cached. |",
      ),
    );
    assert.ok(
      readme.includes(
        "| Allowed methods | Yes | All methods | All HTTP methods reach the origin; only GET and HEAD responses can be cached. |",
      ),
    );

    const pathInputs = findInput(inputs, "cache_behaviors").item_inputs;
    assert.ok(Array.isArray(pathInputs));
    assert.equal(findInput(pathInputs, "allowed_methods").default, "read");
  });

  it("serves the default Ravion domain alongside custom domains behind a toggle", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "ecs_service", "rvn-ecs-web-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);
    const enabled = findInput(inputs, "ravion_domain_enabled");
    assert.equal(enabled.label, "Default Ravion domain");
    assert.equal(enabled.type, "boolean");
    assert.equal(enabled.default, true);
    assert.deepEqual(enabled.show_when, { ravion_managed_domains_enabled: true });
    assert.equal(getTerraformVariable(compiled.module, "ravion_domain_enabled"), "<< module.input.ravion_domain_enabled >>");
    const domain = findInput(inputs, "ravion_domain_name");
    assert.equal(domain.label, "Subdomain");
    assert.equal(domain.default, "<< module.given_id >>");
    assert.equal(domain.suffix, ".<< module.input.cluster_parent_fqdn >>");
    assert.deepEqual(domain.show_when, { ravion_managed_domains_enabled: true, ravion_domain_enabled: true });
    assert.equal(getTerraformVariable(compiled.module, "ravion_domain_name"), "<< module.input.ravion_domain_name >>");
    const customDomains = findInput(inputs, "domains");
    assert.equal(customDomains.label, "Custom domains");
    assert.equal(
      customDomains.description,
      "Served alongside the default Ravion domain when it is on. Ravion manages certificates and listener rules; add the provided DNS records at your DNS provider.",
    );
    assert.equal(customDomains.max_length, 5);
    assert.deepEqual(customDomains.show_when, enabled.show_when);
    assert.deepEqual(findInput(inputs, "host_header_values").show_when, { ravion_managed_domains_enabled: false });
  });

  it("compiles one definition file to canonical module config", async () => {
    const compiled = await compileDefinitionFile(join(fixturesDir, "modules", "networking", "vpc", "ravion-aws-vpc-definition.yml"));

    assert.equal(compiled.published, true);
    assert.equal(compiled.global, undefined);
    assert.equal(compiled.type, "ravion-aws-vpc");
    assert.equal(compiled.name, "AWS VPC");
    assert.equal(compiled.description, "AWS VPC and subnets");
    assert.equal(compiled.version, "1.2.3");
    assert.equal(compiled.releaseDescription, "Add subnet options.");
    assert.deepEqual(compiled.module, {
      inputs: [
        { id: "name", type: "string", label: "Name", required: true },
        { id: "environment", type: "string", label: "Environment", required: true },
        { id: "networking", type: "section", label: "Networking" },
        {
          id: "vpc",
          type: "stack",
          label: "VPC",
          outputs: {
            vpc_id: "VPC ID",
          },
        },
        {
          id: "advanced",
          type: "object",
          label: "Advanced",
          properties: {
            enabled: { type: "boolean", default: true },
          },
        },
      ],
      stack: {
        pipelines: {
          defaults: {
            variant: "standard",
            input: {
              source: {
                repo: "https://github.com/ravionhq/modules",
                ref: "ravion-aws-vpc@1.2.3",
                base_path: "networking/vpc",
              },
            },
          },
          change: { pipeline_id: "terraform-change" },
        },
        ravion_state_backend_workspace: "<< module.given_id >>",
        type: "opentofu",
        source: {
          repo: "https://github.com/ravionhq/modules",
          ref: "ravion-aws-vpc@1.2.3",
          base_path: "networking/vpc",
        },
      },
      deploy: {
        strategy: "rolling",
      },
      readme: "Terraform source https://github.com/ravionhq/modules/tree/ravion-aws-vpc@1.2.3/networking/vpc",
      settings: {
        advanced: {
          retries: 2,
        },
      },
    });
  });

  it("preserves a publication opt-out outside the canonical module config", async () => {
    const compiled = await compileDefinitionFile(join(process.cwd(), "test", "fixtures", "disabled-definition.yml"));

    assert.equal(compiled.published, false);
    assert.equal("published" in compiled.module, false);
  });

  it("preserves a global publication opt-out outside the canonical module config", async () => {
    const compiled = await compileDefinitionFile(join(process.cwd(), "test", "fixtures", "disabled-definition.yml"));

    assert.equal(compiled.global, false);
    assert.equal("global" in compiled.module, false);
  });

  it("compiles EKS cron scheduling controls and keeps the definition unpublished", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-cron-definition.yml"));
    const inputs = getModuleInputs(compiled.module);
    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    const definition = assertRecord(deploy.definition, "module.deploy.definition");
    const values = assertRecord(definition.values, "module.deploy.definition.values");

    assert.equal(compiled.published, false);
    assert.equal(compiled.global, false);
    assert.equal(inputs.some((input) => input.id === "spot_burst_enabled"), false);
    assert.equal(findInput(inputs, "scheduling_enabled").default, true);
    assert.equal(inputs.some((input) => input.id === "suspend"), false);
    assert.equal(
      values.suspend,
      "<< module.input.scheduling_enabled != nil ? !module.input.scheduling_enabled : false >>",
    );
  });

  it("prepares stable EKS definitions and publishes all except cron globally", async () => {
    const definitions = (await compileAllDefinitions(repoRoot)).filter((definition) => definition.type.startsWith("rvn-eks-"));

    assert.deepEqual(definitions.map((definition) => definition.type).sort(), [
      "rvn-eks-addons", "rvn-eks-chart", "rvn-eks-cluster", "rvn-eks-cron", "rvn-eks-web", "rvn-eks-worker",
    ]);
    for (const definition of definitions) {
      assert.equal(definition.published, definition.type !== "rvn-eks-cron", definition.type);
      assert.equal(definition.global, definition.type !== "rvn-eks-cron", definition.type);
      assert.match(definition.version, /^[1-9]\d*\.\d+\.\d+$/, definition.type);
    }
  });

  it("compiles all colocated definitions under module category directories", async () => {
    const compiled = await compileAllDefinitions(join(fixturesDir, "modules"));

    assert.deepEqual(compiled.map((definition) => definition.type), ["ravion-aws-cluster", "ravion-aws-vpc"]);
  });

  it("discovers definitions in new module directories and ignores non-module directories", async () => {
    const rootPath = await mkdtemp(join(tmpdir(), "ravion-discovery-"));
    const definitionPaths = [
      "newdir/foo/x-definition.yml",
      "node_modules/ignored/x-definition.yml",
      "dist/ignored/x-definition.yml",
      "tools/ignored/x-definition.yml",
      "test/ignored/x-definition.yml",
      "partials/ignored/x-definition.yml",
      "charts/ignored/x-definition.yml",
      "trusted-tools/tools/ravion-modules/test/fixtures/x-definition.yml",
      ".hidden/ignored/x-definition.yml",
    ];

    for (const definitionPath of definitionPaths) {
      const filePath = join(rootPath, definitionPath);
      await mkdir(dirname(filePath), { recursive: true });
      await writeFile(filePath, "");
    }

    assert.deepEqual(await findDefinitionFiles(rootPath), [join(rootPath, "newdir", "foo", "x-definition.yml")]);
  });

  it("compiles the RDS storage alarm threshold with a fallback when the input is hidden", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "database", "rds", "rvn-rds-definition.yml"));

    assert.equal(
      getTerraformVariable(compiled.module, "cloudwatch_alarm_storage_threshold"),
      "<< module.input.cloudwatch_alarm_storage_threshold_gib != null ? int(module.input.cloudwatch_alarm_storage_threshold_gib * 1073741824) : 5368709120 >>",
    );
  });

  it("compiles the Aurora memory alarm threshold with a fallback when the input is hidden", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "database", "aurora", "rvn-aurora-definition.yml"));

    assert.equal(
      getTerraformVariable(compiled.module, "cloudwatch_alarm_memory_threshold"),
      "<< module.input.cloudwatch_alarm_memory_threshold_mib != null ? int(module.input.cloudwatch_alarm_memory_threshold_mib * 1048576) : 268435456 >>",
    );
  });

  it("compiles database password preservation with a false fallback when the input is hidden", async () => {
    const rds = await compileDefinitionFile(join(repoRoot, "database", "rds", "rvn-rds-definition.yml"));
    const aurora = await compileDefinitionFile(join(repoRoot, "database", "aurora", "rvn-aurora-definition.yml"));

    assert.equal(
      getTerraformVariable(rds.module, "master_user_password_preservation_enabled"),
      "<< module.input.master_user_password_preservation_enabled || false >>",
    );
    assert.equal(
      getTerraformVariable(aurora.module, "master_user_password_preservation_enabled"),
      "<< module.input.master_user_password_preservation_enabled || false >>",
    );
  });

  it("prevents EKS and database major version downgrades", async () => {
    const eks = await compileDefinitionFile(join(repoRoot, "compute", "eks", "rvn-eks-cluster-definition.yml"));
    const rds = await compileDefinitionFile(join(repoRoot, "database", "rds", "rvn-rds-definition.yml"));
    const aurora = await compileDefinitionFile(join(repoRoot, "database", "aurora", "rvn-aurora-definition.yml"));

    assert.equal(findInput(getModuleInputs(eks.module), "kubernetes_version").min_current_value, true);

    const rdsMajorVersion = findInput(getModuleInputs(rds.module), "engine_major_version");
    assert.equal(rdsMajorVersion.min_current_value, true);
    assert.equal(rdsMajorVersion.immutable, undefined);

    assert.equal(findInput(getModuleInputs(aurora.module), "engine_major_version").min_current_value, true);
  });

  it("compiles EKS web startup and recovery probes with safe path and timeout fallbacks", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-web-definition.yml"));
    const inputs = getModuleInputs(compiled.module);
    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    const definition = assertRecord(deploy.definition, "module.deploy.definition");
    const values = assertRecord(definition.values, "module.deploy.definition.values");
    const probes = assertRecord(values.probes, "module.deploy.definition.values.probes");
    const readiness = assertRecord(probes.readiness, "probes.readiness");
    const liveness = assertRecord(probes.liveness, "probes.liveness");
    const startup = assertRecord(probes.startup, "probes.startup");

    assert.equal(readiness.enabled, true);
    assert.equal(
      readiness.periodSeconds,
      "<< module.input.readiness_probe_period_seconds != nil ? module.input.readiness_probe_period_seconds : 1 >>",
    );
    assert.equal(
      readiness.initialDelaySeconds,
      "<< module.input.probe_initial_delay_seconds != nil ? module.input.probe_initial_delay_seconds : 0 >>",
    );
    assert.equal(
      readiness.failureThreshold,
      "<< module.input.readiness_probe_period_seconds != nil && module.input.readiness_probe_period_seconds >= 10 ? 3 : int((29 + (module.input.readiness_probe_period_seconds != nil ? module.input.readiness_probe_period_seconds : 1)) / (module.input.readiness_probe_period_seconds != nil ? module.input.readiness_probe_period_seconds : 1)) >>",
    );
    assert.equal(findInput(inputs, "readiness_probe_period_seconds").default, 1);
    assert.equal(findInput(inputs, "probe_initial_delay_seconds").default, 0);
    const strategy = assertRecord(values.strategy, "module.deploy.definition.values.strategy");
    assert.equal(
      strategy.maxSurge,
      "<< module.input.rollout_max_surge_percent != nil ? module.input.rollout_max_surge_percent : 100 >>%",
    );
    assert.equal(findInput(inputs, "readiness_probe_period_seconds").min, 1);
    assert.equal(findInput(inputs, "rollout_max_surge_percent").max, 100);
    assert.equal(findInput(inputs, "rollout_max_surge_percent").default, 100);
    assert.equal(findInput(inputs, "rollout_max_surge_percent").collapsible, true);
    assert.equal(liveness.path, "<< module.input.liveness_probe_path || module.input.health_check_path >>");
    assert.equal(
      startup.path,
      "<< module.input.startup_probe_path || module.input.liveness_probe_path || module.input.health_check_path >>",
    );
    assert.equal(
      startup.failureThreshold,
      "<< module.input.startup_timeout_seconds != nil ? int((module.input.startup_timeout_seconds + 4) / 5) : 30 >>",
    );
    assert.equal(
      inputs.findIndex((input) => input.id === "probe_initial_delay_seconds"),
      inputs.findIndex((input) => input.id === "health_check_timeout") + 1,
    );
    assert.equal(inputs.some((input) => input.id === "section_load_balancer"), false);
    assert.equal(inputs.some((input) => input.id === "public_web_service_enabled"), false);
    assert.equal(inputs.some((input) => input.id === "healthy_threshold"), false);
    assert.equal(inputs.some((input) => input.id === "unhealthy_threshold"), false);
  });

  it("compiles EKS worker rollout surge into Helm values with a collapsible full-surge default", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-worker-definition.yml"));
    const input = findInput(getModuleInputs(compiled.module), "rollout_max_surge_percent");
    assert.equal(input.default, 100);
    assert.equal(input.collapsible, true);
    assert.equal(input.min, 1);
    assert.equal(input.max, 100);
    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    const definition = assertRecord(deploy.definition, "module.deploy.definition");
    const values = assertRecord(definition.values, "module.deploy.definition.values");
    const strategy = assertRecord(values.strategy, "values.strategy");
    assert.equal(
      strategy.maxSurge,
      "<< module.input.rollout_max_surge_percent != nil ? module.input.rollout_max_surge_percent : 100 >>%",
    );
  });

  it("compiles EKS worker rollout safety: minimum ready time and an opt-in HTTP health check", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-worker-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    const minReady = findInput(inputs, "min_ready_seconds");
    assert.equal(minReady.type, "number");
    assert.equal(minReady.default, 10);
    assert.equal(minReady.min, 0);
    assert.equal(minReady.max, 300);
    assert.equal(minReady.collapsible, true);

    const enabled = findInput(inputs, "health_check_enabled");
    assert.equal(enabled.type, "boolean");
    assert.equal(enabled.default, false);
    for (const [inputId, type] of [
      ["health_check_port", "number"],
      ["health_check_path", "string"],
      ["readiness_probe_period_seconds", "number"],
      ["startup_probe_enabled", "boolean"],
    ] as const) {
      const input = findInput(inputs, inputId);
      assert.equal(input.type, type);
      assert.deepEqual(input.show_when, { health_check_enabled: true });
    }
    assert.equal(findInput(inputs, "health_check_port").min, 1);
    assert.equal(findInput(inputs, "health_check_port").max, 65535);
    assert.equal(findInput(inputs, "health_check_path").default, "/");
    assert.equal(findInput(inputs, "readiness_probe_period_seconds").default, 5);
    assert.equal(findInput(inputs, "startup_probe_enabled").default, false);
    assert.deepEqual(findInput(inputs, "startup_timeout_seconds").show_when, {
      health_check_enabled: true,
      startup_probe_enabled: true,
    });
    assert.equal(findInput(inputs, "startup_timeout_seconds").default, 150);
    assert.equal(inputs.some((input) => input.id === "liveness_probe_enabled"), false);

    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    const definition = assertRecord(deploy.definition, "module.deploy.definition");
    const values = assertRecord(definition.values, "module.deploy.definition.values");
    assert.equal(
      values.minReadySeconds,
      "<< module.input.min_ready_seconds != nil ? module.input.min_ready_seconds : 10 >>",
    );
    const probes = assertRecord(values.probes, "values.probes");
    const readiness = assertRecord(probes.readiness, "values.probes.readiness");
    const startup = assertRecord(probes.startup, "values.probes.startup");
    assert.equal(readiness.enabled, "<< module.input.health_check_enabled == true >>");
    assert.equal(readiness.path, '<< module.input.health_check_path || "/" >>');
    assert.equal(readiness.port, "<< module.input.health_check_port >>");
    assert.equal(
      readiness.periodSeconds,
      "<< module.input.readiness_probe_period_seconds != nil ? module.input.readiness_probe_period_seconds : 5 >>",
    );
    assert.equal(
      startup.enabled,
      "<< module.input.health_check_enabled == true && module.input.startup_probe_enabled == true >>",
    );
    assert.equal(
      startup.failureThreshold,
      "<< module.input.startup_timeout_seconds != nil ? int((module.input.startup_timeout_seconds + 4) / 5) : 30 >>",
    );
  });

  it("compiles EKS web and worker Spot burst inputs with nil-safe KEDA wiring", async () => {
    for (const [name, inputDefault, scaleDownWindow] of [
      ["rvn-eks-web", 2, 300],
      ["rvn-eks-worker", 1, 600],
    ] as const) {
      const compiled = await compileDefinitionFile(
        join(repoRoot, "compute", "eks_service", `${name}-definition.yml`),
      );
      const inputs = getModuleInputs(compiled.module);
      const burstEnabled = findInput(inputs, "spot_burst_enabled");
      assert.equal(burstEnabled.type, "boolean");
      assert.equal(burstEnabled.default, false);
      assert.deepEqual(burstEnabled.show_when, { compute_target: "on_demand" });

      for (const [inputId, defaultValue] of [
        ["spot_burst_baseline_replicas", 2],
        ["spot_burst_min_replicas", 0],
        ["spot_burst_max_replicas", 8],
        ["spot_burst_polling_interval", 30],
        ["spot_burst_cooldown_period", 300],
      ] as const) {
        const input = findInput(inputs, inputId);
        assert.equal(input.type, "number");
        assert.equal(input.default, defaultValue);
        assert.deepEqual(input.show_when, {
          compute_target: "on_demand",
          spot_burst_enabled: true,
        });
      }
      assert.equal(findInput(inputs, "spot_burst_baseline_replicas").min, 1);
      assert.equal(findInput(inputs, "spot_burst_min_replicas").label, "Minimum Spot pods");
      assert.equal(findInput(inputs, "spot_burst_min_replicas").min, 0);
      assert.equal(findInput(inputs, "spot_burst_min_replicas").max, 1000);
      assert.equal(findInput(inputs, "spot_burst_max_replicas").min, 1);
      assert.equal(findInput(inputs, "spot_burst_polling_interval").min, 1);
      assert.equal(findInput(inputs, "spot_burst_cooldown_period").min, 0);
      // The pool shrinks a few pods at a time after the window instead of
      // dropping from its maximum to its minimum in one step.
      for (const [inputId, defaultValue, min, max] of [
        ["spot_burst_scale_down_window", scaleDownWindow, 0, 3600],
        ["spot_burst_scale_down_pods", 2, 1, 1000],
        ["spot_burst_scale_down_percent", 25, 1, 100],
      ] as const) {
        const input = findInput(inputs, inputId);
        assert.equal(input.type, "number");
        assert.equal(input.default, defaultValue);
        assert.equal(input.min, min);
        assert.equal(input.max, max);
        assert.equal(input.collapsible, true);
        assert.deepEqual(input.show_when, {
          compute_target: "on_demand",
          spot_burst_enabled: true,
        });
      }
      const triggers = findInput(inputs, "spot_burst_triggers");
      assert.equal(triggers.type, "array");
      assert.equal(triggers.required, true);
      assert.equal(triggers.default, undefined);
      assert.match(String(triggers.description), /if the minimum is zero/i);
      assert.match(String(triggers.description), /CPU or memory alone/);
      assert.deepEqual(triggers.show_when, {
        compute_target: "on_demand",
        spot_burst_enabled: true,
      });

      const autoscalingEnabled = findInput(inputs, "autoscaling_enabled");
      assert.deepEqual(autoscalingEnabled.show_when, {
        spot_burst_enabled: { not: true },
      });
      assert.deepEqual(findInput(inputs, "replica_count").show_when, {
        autoscaling_enabled: false,
        spot_burst_enabled: { not: true },
      });

      const addons = findInput(inputs, "addons");
      const addonInputs = (addons.mapped_inputs as unknown[]).map((input) =>
        assertRecord(input, `${name} addons.mapped_inputs[]`),
      );
      const kedaEnabled = findInput(addonInputs, "keda_enabled");
      assert.equal(kedaEnabled.type, "boolean");
      assert.equal(Object.hasOwn(kedaEnabled, "required"), false);
      assert.equal(addons.required, name === "rvn-eks-web");
      assert.equal(
        kedaEnabled.default,
        "<< ref.output.keda_enabled == true >>",
      );

      const deploy = assertRecord(compiled.module.deploy, `${name}.deploy`);
      const definition = assertRecord(deploy.definition, `${name}.deploy.definition`);
      const values = assertRecord(definition.values, `${name}.deploy.definition.values`);
      const spotBurst = assertRecord(values.spotBurst, `${name}.spotBurst`);
      const autoscaling = assertRecord(values.autoscaling, `${name}.autoscaling`);
      assert.equal(
        spotBurst.enabled,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" >>',
      );
      assert.equal(spotBurst.kedaEnabled, "<< module.input.keda_enabled == true >>");
      assert.equal(
        spotBurst.baselineReplicas,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_baseline_replicas != nil ? module.input.spot_burst_baseline_replicas : 2 >>',
      );
      assert.equal(
        spotBurst.minReplicas,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_min_replicas != nil ? module.input.spot_burst_min_replicas : 0 >>',
      );
      assert.equal(
        spotBurst.maxReplicas,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_max_replicas != nil ? module.input.spot_burst_max_replicas : 8 >>',
      );
      assert.equal(
        spotBurst.pollingInterval,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_polling_interval != nil ? module.input.spot_burst_polling_interval : 30 >>',
      );
      assert.equal(
        spotBurst.cooldownPeriod,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_cooldown_period != nil ? module.input.spot_burst_cooldown_period : 300 >>',
      );
      assert.equal(
        spotBurst.triggers,
        '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" && module.input.spot_burst_triggers != nil ? module.input.spot_burst_triggers : [] >>',
      );
      const scaleDown = assertRecord(spotBurst.scaleDown, `${name}.spotBurst.scaleDown`);
      assert.deepEqual(scaleDown, {
        stabilizationWindowSeconds: `<< module.input.spot_burst_scale_down_window != nil ? module.input.spot_burst_scale_down_window : ${scaleDownWindow} >>`,
        podsPerPeriod: "<< module.input.spot_burst_scale_down_pods != nil ? module.input.spot_burst_scale_down_pods : 2 >>",
        percentPerPeriod: "<< module.input.spot_burst_scale_down_percent != nil ? module.input.spot_burst_scale_down_percent : 25 >>",
      });
      assert.equal(
        autoscaling.enabled,
        name === "rvn-eks-web"
          ? '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" ? false : (module.input.autoscaling_enabled != nil ? module.input.autoscaling_enabled : true) >>'
          : '<< module.input.spot_burst_enabled == true && module.input.compute_target == "on_demand" ? false : (module.input.autoscaling_enabled != nil ? module.input.autoscaling_enabled : false) >>',
      );
      const replicaCount = String(values.replicaCount);
      assert.match(
        replicaCount,
        name === "rvn-eks-web"
          ? /module\.input\.autoscaling_enabled != false \?/
          : /module\.input\.autoscaling_enabled == true \?/,
      );
      assert.doesNotMatch(replicaCount, /module\.input\.autoscaling_enabled \?/);
      assert.ok(
        replicaCount.includes(
          `module.input.replica_count != nil ? module.input.replica_count : ${inputDefault}) >>`,
        ),
      );
      assert.match(
        String(values.affinity),
        /module\.input\.spot_burst_enabled == true && module\.input\.compute_target == "on_demand" \? \{\}/,
      );
    }
  });

  it("limits EKS deploy environment variables to allowlisted names without replacing module values", async () => {
    const deployEnv =
      "<< (module.input.environment_variables != nil ? module.input.environment_variables : []) | concat(module.input.deploy_environment_variable_names != nil && deploy.input.environment_variables != nil ? map(filter(deploy.input.environment_variables, #.name in module.input.deploy_environment_variable_names && #.value != nil && !(#.name in map(module.input.environment_variables ?? [], .name)) && !(#.name in map(module.input.secrets ?? [], .name))), {\"name\": #.name, \"value\": string(#.value)}) : []) >>";
    const helmEnv = async (name: string) => {
      const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", `rvn-eks-${name}-definition.yml`));
      const inputs = getModuleInputs(compiled.module);
      const allowlist = findInput(inputs, "deploy_environment_variable_names");
      assert.equal(allowlist.type, "string_array");
      assert.equal(allowlist.add_button_label, "Add env var name");
      const deploy = assertRecord(compiled.module.deploy, `${name}.deploy`);
      const definition = assertRecord(deploy.definition, `${name}.deploy.definition`);
      const values = assertRecord(definition.values, `${name}.deploy.definition.values`);
      const deployEnvironmentVariables = findInput(
        getDeployInputs(compiled.module),
        "environment_variables",
      );
      assert.equal(deployEnvironmentVariables.label, "Environment variables");
      assert.equal(deployEnvironmentVariables.type, "array");
      assert.equal(deployEnvironmentVariables.required, false);
      assert.equal(
        deployEnvironmentVariables.placeholder,
        "- name: LOG_LEVEL\n  value: info",
      );
      assert.equal(
        deployEnvironmentVariables.description,
        [
          "Plain environment variables to set for this deploy.",
          "Only names listed in the module's",
          "Deploy-provided environment variables input are applied; others are ignored.",
          "Can't replace a runtime variable or secret.",
        ].join(" "),
      );
      return values.env;
    };
    assert.equal(await helmEnv("worker"), deployEnv);
    assert.equal(
      await helmEnv("web"),
      '<< [{"name": "PORT", "value": string(module.input.container_port)}] | concat(module.input.environment_variables != nil ? module.input.environment_variables : []) | concat(module.input.deploy_environment_variable_names != nil && deploy.input.environment_variables != nil ? map(filter(deploy.input.environment_variables, #.name != "PORT" && #.name in module.input.deploy_environment_variable_names && #.value != nil && !(#.name in map(module.input.environment_variables ?? [], .name)) && !(#.name in map(module.input.secrets ?? [], .name))), {"name": #.name, "value": string(#.value)}) : []) >>',
    );
    assert.equal(await helmEnv("cron"), deployEnv);
  });

  it("exposes allowlisted deploy environment variable inputs for ECS services", async () => {
    for (const name of ["web", "worker", "nlb"]) {
      const compiled = await compileDefinitionFile(
        join(repoRoot, "compute", "ecs_service", `rvn-ecs-${name}-definition.yml`),
      );
      const inputs = getModuleInputs(compiled.module);
      const allowlist = findInput(inputs, "deploy_environment_variable_names");
      assert.equal(allowlist.label, "Deploy-provided environment variables");
      assert.equal(allowlist.type, "string_array");
      assert.equal(allowlist.add_button_label, "Add env var name");
      assert.equal(allowlist.collapsible, true);
      assert.equal(allowlist.required, false);
      assert.equal(
        allowlist.description,
        "Names a pipeline deploy step may set with `input.environment_variables` for the primary container. Plain values only; can't replace a runtime variable or secret.",
      );

      const deployEnvironmentVariables = findInput(
        getDeployInputs(compiled.module),
        "environment_variables",
      );
      assert.equal(deployEnvironmentVariables.label, "Environment variables");
      assert.equal(deployEnvironmentVariables.type, "array");
      assert.equal(deployEnvironmentVariables.required, false);
      assert.equal(
        deployEnvironmentVariables.placeholder,
        "- name: LOG_LEVEL\n  value: info",
      );
      assert.equal(
        deployEnvironmentVariables.description,
        [
          "Plain environment variables to set for this deploy.",
          "Only names listed in the module's",
          "Deploy-provided environment variables input are applied; others are ignored.",
          "Can't replace a runtime variable or secret.",
        ].join(" "),
      );
    }
  });

  it("puts every EKS workload environment variable in the Environment variables section, as on ECS", async () => {
    for (const name of ["web", "worker", "cron"]) {
      const compiled = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", `rvn-eks-${name}-definition.yml`));
      const sectionOf = new Map<string, string>();
      let section = "";
      for (const input of getModuleInputs(compiled.module)) {
        if (input.type === "section") section = String(input.id);
        else sectionOf.set(String(input.id), section);
      }
      for (const id of ["build_environment_variables", "dockerfile_environment_variable_injection_enabled", "environment_variables", "secrets", "deploy_environment_variable_names"]) {
        assert.equal(sectionOf.get(id), "section_app_config", `rvn-eks-${name} ${id}`);
      }
    }
  });

  it("compiles EKS capacity forms and workload placement with safe defaults", async () => {
    const cluster = await compileDefinitionFile(join(repoRoot, "compute", "eks", "rvn-eks-cluster-definition.yml"));
    const addons = await compileDefinitionFile(join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"));
    const web = await compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-web-definition.yml"));
    const clusterInputs = getModuleInputs(cluster.module);

    const additionalNodeGroups = findInput(clusterInputs, "node_groups");
    assert.equal(additionalNodeGroups.type, "object_map");
    const additionalNodeGroupInputs = additionalNodeGroups.item_inputs;
    assert.ok(Array.isArray(additionalNodeGroupInputs));
    const additionalNodeGroupFields = additionalNodeGroupInputs.map((input) =>
      assertRecord(input, "node_groups.item_inputs[]"),
    );
    assert.equal(
      additionalNodeGroupFields.some((input) => input.id === "desired_size"),
      false,
    );
    const additionalMinSize = findInput(additionalNodeGroupFields, "min_size");
    const additionalMaxSize = findInput(additionalNodeGroupFields, "max_size");
    assert.equal(additionalNodeGroupFields.some((input) => input.id === "min_nodes" || input.id === "max_nodes"), false);
    assert.equal(additionalMinSize.label, "Minimum nodes");
    assert.equal(additionalMaxSize.label, "Maximum nodes");
    assert.match(String(additionalMinSize.description), /rolling node updates/);
    assert.match(String(additionalMaxSize.description), /pods stay pending/);
    assert.equal(clusterInputs.some((input) => input.id === "system_node_min_size" || input.id === "system_node_max_size"), false);
    const systemNodeMinNodes = findInput(clusterInputs, "system_node_min_nodes");
    const systemNodeMaxNodes = findInput(clusterInputs, "system_node_max_nodes");
    assert.equal(systemNodeMinNodes.label, "Minimum nodes");
    assert.equal(systemNodeMaxNodes.label, "Maximum nodes");
    assert.deepEqual(systemNodeMinNodes.moved_from, ["system_node_min_size"]);
    assert.deepEqual(systemNodeMaxNodes.moved_from, ["system_node_max_size"]);
    assert.equal(systemNodeMinNodes.default, 2);
    assert.equal(systemNodeMaxNodes.default, 2);
    assert.match(String(systemNodeMinNodes.description), /EC2 nodes/);
    assert.match(String(systemNodeMaxNodes.description), /EC2 nodes/);
    assert.match(String(systemNodeMinNodes.description), /cluster add-ons/);
    assert.match(String(systemNodeMaxNodes.description), /Karpenter/);
    assert.equal(
      getTerraformVariableAt(cluster.module, "system_node_group", "min_size"),
      "<< module.input.system_node_min_nodes >>",
    );
    assert.equal(
      getTerraformVariableAt(cluster.module, "system_node_group", "max_size"),
      "<< module.input.system_node_max_nodes >>",
    );
    // Taints keep the system group for pods that tolerate them (Karpenter,
    // CoreDNS, Operator coordinators), so everything else lands on
    // Karpenter-managed capacity. Same shape as an additional group's taints.
    const systemNodeTaints = findInput(clusterInputs, "system_node_taints");
    assert.equal(systemNodeTaints.type, "object_array");
    assert.deepEqual(systemNodeTaints.default, []);
    assert.deepEqual(systemNodeTaints.item_inputs, findInput(additionalNodeGroupFields, "taints").item_inputs);
    assert.equal(
      getTerraformVariableAt(cluster.module, "system_node_group", "taints"),
      "<< module.input.system_node_taints || [] >>",
    );
    assert.ok(clusterInputs.findIndex((input) => input.id === "system_node_disk_size") < clusterInputs.findIndex((input) => input.id === "system_node_taints"));
    assert.ok(clusterInputs.findIndex((input) => input.id === "system_node_taints") < clusterInputs.findIndex((input) => input.id === "node_groups"));
    for (const inputId of [
      "system_node_capacity_type",
      "system_node_instance_types",
      "system_node_min_nodes",
      "system_node_max_nodes",
      "system_node_disk_size",
      "system_node_taints",
    ]) {
      assert.equal(findInput(clusterInputs, inputId).collapsible, true, `${inputId} should be collapsible`);
    }
    assert.equal(clusterInputs.some((input) => input.id === "section_system_nodes"), false);
    assert.equal(clusterInputs.some((input) => input.id === "section_application_capacity"), false);
    assert.match(String(findInput(clusterInputs, "section_capacity").description), /Without Karpenter, nothing adds nodes/);
    assert.ok(clusterInputs.findIndex((input) => input.id === "section_capacity") < clusterInputs.findIndex((input) => input.id === "system_node_capacity_type"));
    assert.ok(clusterInputs.findIndex((input) => input.id === "system_node_capacity_type") < clusterInputs.findIndex((input) => input.id === "system_node_instance_types"));
    assert.ok(clusterInputs.findIndex((input) => input.id === "system_node_disk_size") < clusterInputs.findIndex((input) => input.id === "node_groups"));
    assert.equal(clusterInputs.some((input) => input.id === "section_endpoint"), false);
    assert.ok(clusterInputs.findIndex((input) => input.id === "section_access") < clusterInputs.findIndex((input) => input.id === "endpoint_private_access_enabled"));
    assert.ok(clusterInputs.findIndex((input) => input.id === "section_fargate") < clusterInputs.findIndex((input) => input.id === "section_access"));
    assert.ok(clusterInputs.findIndex((input) => input.id === "access_entries") < clusterInputs.findIndex((input) => input.id === "section_observability"));
    assert.equal(clusterInputs.some((input) => input.id === "ravion_runner_security_group_creation_enabled"), false);
    assert.equal(clusterInputs.some((input) => input.id === "public_access_cidrs"), false);
    assert.equal(clusterInputs.some((input) => input.id === "enabled_cluster_log_types"), false);
    assert.equal(clusterInputs.some((input) => input.id === "cluster_log_retention_in_days"), false);

    const systemNodeInstanceTypes = findInput(clusterInputs, "system_node_instance_types");
    assert.equal(systemNodeInstanceTypes.type, "string_array");
    assert.deepEqual(systemNodeInstanceTypes.default, ["t3.medium"]);
    assert.equal(
      systemNodeInstanceTypes.values,
      "$values:aws/ec2/instances?awsAccountId=<<module.input.aws_account_id>>&region=<<module.input.aws_region>>",
    );
    assert.equal(
      findInput(additionalNodeGroupFields, "instance_types").values,
      systemNodeInstanceTypes.values,
    );

    const fargateProfiles = findInput(clusterInputs, "fargate_profiles");
    assert.equal(fargateProfiles.type, "object_map");
    const fargateProfileFields = (fargateProfiles.item_inputs as unknown[]).map((input) =>
      assertRecord(input, "fargate_profiles.item_inputs[]"),
    );
    const fargateSelectors = findInput(fargateProfileFields, "selectors");
    assert.equal(fargateSelectors.type, "object_array");
    assert.equal(fargateSelectors.required, true);
    assert.equal(fargateSelectors.add_button_label, undefined);
    const fargateSelectorFields = (fargateSelectors.item_inputs as unknown[]).map((input) =>
      assertRecord(input, "fargate_profiles.selectors.item_inputs[]"),
    );
    assert.equal(findInput(fargateSelectorFields, "namespace").required, true);
    assert.equal(findInput(fargateSelectorFields, "labels").type, "keyvalue");
    assert.equal(findInput(fargateProfileFields, "subnet_ids").type, "string_array");
    assert.equal(findInput(fargateProfileFields, "pod_execution_role_arn").type, "string");

    const accessEntries = findInput(clusterInputs, "access_entries");
    assert.equal(accessEntries.type, "object_map");
    const accessEntryFields = (accessEntries.item_inputs as unknown[]).map((input) =>
      assertRecord(input, "access_entries.item_inputs[]"),
    );
    assert.equal(findInput(accessEntryFields, "principal_arn").required, true);
    const policyAssociations = findInput(accessEntryFields, "policy_associations");
    assert.equal(policyAssociations.type, "object_map");
    const policyAssociationFields = (policyAssociations.item_inputs as unknown[]).map((input) =>
      assertRecord(input, "access_entries.policy_associations.item_inputs[]"),
    );
    assert.equal(findInput(policyAssociationFields, "policy_arn").required, true);
    assert.equal(findInput(policyAssociationFields, "access_scope_type").default, "cluster");
    assert.deepEqual(findInput(policyAssociationFields, "access_scope_namespaces").show_when, {
      access_scope_type: "namespace",
    });

    const systemNodeGroup = assertRecord(getTerraformVariable(cluster.module, "system_node_group"), "system_node_group");
    assert.equal(systemNodeGroup.instance_types, "<< module.input.system_node_instance_types >>");
    assert.equal("desired_size" in systemNodeGroup, false);
    assert.equal(getTerraformVariable(cluster.module, "ravion_runner_security_group_creation_enabled"), undefined);

    const karpenterNodePool = assertRecord(
      getTerraformVariable(addons.module, "karpenter_default_node_pool"),
      "karpenter_default_node_pool",
    );
    assert.equal(
      karpenterNodePool.capacity_types,
      '<< module.input.karpenter_default_node_pool_capacity_types != nil ? module.input.karpenter_default_node_pool_capacity_types : ["on-demand", "spot"] >>',
    );

    const addonsInputs = getModuleInputs(addons.module);
    const spotWarm = findInput(addonsInputs, "karpenter_spot_warm_min_instances");
    assert.equal(spotWarm.label, "Minimum warm Spot instances");
    assert.equal(spotWarm.default, 0);
    assert.equal(spotWarm.min, 0);
    assert.deepEqual(spotWarm.show_when, {
      karpenter_default_node_pool_creation_enabled: true,
      karpenter_enabled: true,
    });
    assert.equal(
      getTerraformVariable(addons.module, "karpenter_spot_warm_min_instances"),
      "<< module.input.karpenter_enabled == true && (module.input.karpenter_default_node_pool_creation_enabled != nil ? module.input.karpenter_default_node_pool_creation_enabled : true) && module.input.karpenter_spot_warm_min_instances != nil ? module.input.karpenter_spot_warm_min_instances : 0 >>",
    );
    const kedaEnabled = findInput(addonsInputs, "keda_enabled");
    assert.equal(kedaEnabled.default, false);
    assert.equal(
      getTerraformVariable(addons.module, "keda_enabled"),
      "<< module.input.keda_enabled == true >>",
    );
    assert.deepEqual(findInput(addonsInputs, "keda_namespace").show_when, {
      keda_enabled: true,
    });
    assert.deepEqual(findInput(addonsInputs, "keda_chart_version").show_when, {
      keda_enabled: true,
    });
    assert.equal(
      getTerraformVariable(addons.module, "keda_namespace"),
      '<< module.input.keda_enabled == true && module.input.keda_namespace != nil ? module.input.keda_namespace : "keda" >>',
    );
    assert.equal(
      getTerraformVariable(addons.module, "keda_chart_version"),
      '<< module.input.keda_enabled == true && module.input.keda_chart_version != nil ? module.input.keda_chart_version : "2.20.2" >>',
    );
    const addonsCluster = findInput(addonsInputs, "cluster");
    const addonsClusterMappedInputs = (addonsCluster.mapped_inputs as unknown[]).map((input) =>
      assertRecord(input, "addons.cluster.mapped_inputs[]"),
    );
    const runnerSecurityGroup = findInput(addonsClusterMappedInputs, "ravion_runner_security_group_id");
    assert.equal(runnerSecurityGroup.default, "<<ref.stack.output.ravion_runner_security_group_id>>");
    assert.equal(runnerSecurityGroup.immutable, true);

    const addonsStack = assertRecord(addons.module.stack, "addons.module.stack");
    const addonsPipelines = assertRecord(addonsStack.pipelines, "addons.module.stack.pipelines");
    const addonsDefaults = assertRecord(addonsPipelines.defaults, "addons.module.stack.pipelines.defaults");
    const addonsPipelineInput = assertRecord(addonsDefaults.input, "addons.module.stack.pipelines.defaults.input");
    assert.deepEqual(addonsPipelineInput.execution_environment_overrides, {
      security_group: "<< module.input.ravion_runner_security_group_id >>",
    });

    const addonsUi = assertRecord(addons.module.ui, "addons.module.ui");
    const addonsMetrics = addonsUi.metrics;
    assert.ok(Array.isArray(addonsMetrics), "addons.module.ui.metrics should be an array");
    for (const metric of addonsMetrics) {
      const metricRecord = assertRecord(metric, "addons.module.ui.metrics[]");
      const source = assertRecord(metricRecord.source, `addons metric ${String(metricRecord.id)} source`);
      assert.ok(source.type === "amp" || source.type === "eks_prometheus", `addons metric ${String(metricRecord.id)} must use a selected Prometheus-compatible store`);
      assert.match(String(metricRecord.enabled), /stack.output.metrics_rendering_providers/, "metrics must be gated on their selected provider");
    }

    const deploy = assertRecord(web.module.deploy, "module.deploy");
    const webInputs = getModuleInputs(web.module);
    const computeTarget = findInput(webInputs, "compute_target");
    assert.equal(computeTarget.default, "any");
    assert.deepEqual(computeTarget.moved_from, ["capacity_type"]);
    assert.deepEqual(getValueOptions(computeTarget), ["any", "on_demand", "spot", "fargate"]);
    const clusterInput = findInput(webInputs, "cluster");
    const mappedInputs = (clusterInput.mapped_inputs as unknown[]).map((input) =>
      assertRecord(input, "cluster.mapped_inputs[]"),
    );
    const clusterPrivateSubnetIds = findInput(mappedInputs, "cluster_private_subnet_ids");
    assert.equal(clusterPrivateSubnetIds.required, true);
    assert.deepEqual(clusterPrivateSubnetIds.show_when, { compute_target: "fargate" });
    const definition = assertRecord(deploy.definition, "module.deploy.definition");
    const values = assertRecord(definition.values, "module.deploy.definition.values");
    assert.match(
      String(values.affinity),
      /module\.input\.spot_burst_enabled == true && module\.input\.compute_target == "on_demand" \? \{\}/,
    );
    assert.match(
      String(values.affinity),
      /"eks\.amazonaws\.com\/capacityType"/,
    );
    assert.equal(
      values.podLabels,
      '<< module.input.compute_target == "fargate" ? {"eks.amazonaws.com/fargate-profile": module.input.name + "-fargate"} : {} >>',
    );
    assert.equal(
      values.podAnnotations,
      '<< module.input.compute_target == "on_demand" || module.input.compute_target == "spot" ? {"eks.amazonaws.com/compute-type": "ec2"} : {} >>',
    );
    assert.equal(
      getTerraformVariable(web.module, "fargate_profile"),
      '<< module.input.compute_target == "fargate" ? {"name": module.input.name + "-fargate", "subnet_ids": module.input.cluster_private_subnet_ids, "selectors": [{"namespace": module.input.namespace, "labels": {"app.kubernetes.io/instance": module.input.name}}]} : nil >>',
    );
  });

  it("enables Metrics Server on managed EKS clusters unless advanced Terraform variables disable it", async () => {
    const cluster = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "rvn-eks-cluster-definition.yml"),
    );
    const addons = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"),
    );
    assert.equal(getModuleInputs(cluster.module).some((input) => input.id === "metrics_server_enabled"), false);
    assert.equal(getTerraformVariable(cluster.module, "metrics_server_enabled"), true);
    assert.equal(getTerraformVariable(cluster.module, "...overrides"), "<< module.input.advanced_terraform_variables >>");
    assert.equal(getTerraformVariable(addons.module, "metrics_server_enabled"), undefined);
    assert.equal(getTerraformVariable(addons.module, "metrics_server_chart_version"), undefined);
  });

  it("defaults EKS observability to S3 metrics and traces with nil-safe hidden settings", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);
    assert.deepEqual(findInput(inputs, "metrics_providers").default, ["prometheus"]);
    assert.equal(findInput(inputs, "traces_enabled").default, true);
    assert.equal(findInput(inputs, "ebs_csi_driver_enabled").default, true);
    assert.equal(findInput(inputs, "prometheus_s3_storage_enabled").default, true);
    assert.deepEqual(findInput(inputs, "prometheus_s3_retention_days").show_when, {
      metrics_enabled: true, metrics_providers: "prometheus", prometheus_s3_storage_enabled: true,
    });
    assert.equal(getTerraformVariable(compiled.module, "metrics_providers"),
      '<< module.input.metrics_enabled == false ? [] : (module.input.metrics_providers != nil ? module.input.metrics_providers : ["prometheus"]) >>');
    const prometheus = assertRecord(getTerraformVariable(compiled.module, "metrics_prometheus"), "metrics_prometheus");
    assert.equal(prometheus.s3_storage_enabled,
      "<< module.input.prometheus_s3_storage_enabled != nil ? module.input.prometheus_s3_storage_enabled : true >>");
    assert.equal(prometheus.s3_retention_days,
      "<< module.input.prometheus_s3_retention_days != nil ? module.input.prometheus_s3_retention_days : 365 >>");

    const destinations = findInput(inputs, "traces_destinations");
    assert.equal(destinations.type, "object_array");
    assert.deepEqual(destinations.default, [{ destination: "tempo" }]);
    assert.equal(getTerraformVariable(compiled.module, "traces_destinations"),
      '<< module.input.traces_enabled == false ? [] : (module.input.traces_destinations != nil ? module.input.traces_destinations : [{"destination": "tempo"}]) >>');
    assert.ok(Array.isArray(destinations.item_inputs));
    const destinationFields = destinations.item_inputs.map((input) =>
      assertRecord(input, "traces_destinations.item_inputs[]"),
    );
    assert.equal(findInput(destinationFields, "persistence_enabled").default, true);
    assert.deepEqual(findInput(destinationFields, "storage_class").show_when, {
      destination: "tempo", persistence_enabled: true,
    });

    const ui = assertRecord(compiled.module.ui, "ui");
    assert.ok(Array.isArray(ui.metrics));
    const charts: unknown[] = ui.metrics;
    for (const id of ["node_cpu", "node_cpu_allocatable", "node_memory", "nodes_ready", "pods_running", "pods_pending"]) {
      const entries = charts.filter((entry) => assertRecord(entry, "metric").id === id);
      assert.equal(entries.length, 2);
      assert.equal(assertRecord(assertRecord(entries[0], "metric").source, "source").type, "amp");
      const metric = assertRecord(entries[1], "metric");
      const source = assertRecord(metric.source, "source");
      assert.equal(source.type, "eks_prometheus");
      assert.equal(source.endpoint, "<< stack.output.prometheus_endpoint >>");
      assert.equal(source.cluster_arn, "<< stack.output.cluster_arn >>");
      assert.match(String(metric.enabled), /"prometheus" in stack.output.metrics_rendering_providers/);
      assert.doesNotMatch(String(metric.enabled), /"amp"/, "the Prometheus link stays in the chain beside AMP, as its fallback");
    }
  });

  it("serves EKS add-ons Grafana on a load balancer or through an ingress", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);
    const method = findInput(inputs, "grafana_access_method");
    assert.equal(method.default, "load_balancer");
    assert.ok(Array.isArray(method.values));
    assert.deepEqual(method.values.map((value) => assertRecord(value, "grafana_access_method.values[]").value), ["load_balancer", "ingress"]);
    assert.deepEqual(findInput(inputs, "grafana_load_balancer").show_when, {
      grafana_access_enabled: true, grafana_access_method: "load_balancer", grafana_enabled: true,
    });
    assert.deepEqual(findInput(inputs, "grafana_ingress_class_name").show_when, {
      grafana_access_enabled: true, grafana_access_method: "ingress", grafana_enabled: true,
    });

    const access = assertRecord(getTerraformVariable(compiled.module, "grafana_access"), "grafana_access");
    assert.equal(access.method, '<< module.input.grafana_access_method || "load_balancer" >>');
    assert.equal(access.ingress_class_name, "<< module.input.grafana_ingress_class_name >>");
    assert.equal(access.ingress_annotations,
      "<< module.input.grafana_ingress_annotations != nil ? module.input.grafana_ingress_annotations : {} >>");
  });

  it("compiles concise EKS add-on guidance and input constraints", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);

    const nodeLifetime = findInput(inputs, "karpenter_default_node_pool_expire_after");
    assert.match(String(nodeLifetime.description), /1h30m.*720h.*Never/);
    assert.deepEqual(nodeLifetime.patterns, [
      {
        message: "Use integer segments with s, m, or h, such as 1h30m or 720h, or Never.",
        pattern: "^(([0-9]+(s|m|h))+|Never)$",
      },
    ]);

    const lokiRetention = findInput(inputs, "loki_retention_days");
    assert.equal(lokiRetention.min, 1);
    assert.equal(lokiRetention.max, 3650);
    assert.equal(lokiRetention.collapsible, true);
    assert.equal(inputs.some((input) => input.id === "log_retention_days"), false);
    assert.equal(findInput(inputs, "karpenter_default_node_pool_creation_enabled").collapsible, true);
    assert.equal(findInput(inputs, "prometheus_retention_days").min, 1);
    assert.match(
      String(findInput(inputs, "cloudwatch_application_signals_namespaces").description),
      /does not add injection annotations/,
    );
    const operator = findInput(inputs, "ravion_operator_enabled");
    assert.equal(inputs.some((input) => input.id === "ravion_operator_deploy_enabled"), false);
    assert.equal(operator.default, true);
    assert.deepEqual(operator.moved_from, ["beacon_enabled"]);
    for (const id of [
      "ravion_operator_execution_jobs_enabled",
      "ravion_operator_namespaces_creation_enabled",
      "ravion_operator_deploy_namespaces",
      "ravion_operator_self_update_enabled",
      "ravion_operator_full_management_enabled",
      "ravion_operator_execution_image",
      "ravion_operator_chart_version",
      "ravion_operator_execution_max_concurrent",
      "ravion_operator_warm_capacity",
      "ravion_operator_coordinator_enabled",
      "ravion_operator_coordinator_adaptive_enabled",
      "ravion_operator_coordinator_replicas",
      "ravion_operator_coordinator_distinct_nodes_enabled",
    ]) {
      assert.equal(inputs.some((input) => input.id === id), false, `${id} is managed automatically`);
    }
    assert.equal(
      getTerraformVariable(compiled.module, "ravion_operator_chart_version"),
      "0.5.11",
    );
    assert.equal(inputs.some((input) => input.id === "system_node_labels"), false, "system_node_labels is managed automatically");
    assert.deepEqual(getTerraformVariable(compiled.module, "system_node_labels"), {role: "system"});
    for (const id of ["ravion_operator_execution_jobs_enabled", "ravion_operator_full_management_enabled", "ravion_operator_coordinator_enabled"]) {
      assert.equal(getTerraformVariable(compiled.module, id), true);
    }
    for (const id of ["ravion_operator_namespaces_creation_enabled", "ravion_operator_self_update_enabled", "ravion_operator_deploy_namespaces"]) {
      assert.equal(getTerraformVariable(compiled.module, id), undefined, `${id} uses its Terraform default`);
    }
    assert.deepEqual(findInput(inputs, "logs_excluded_namespaces").default, [
      "kube-system", "kube-node-lease", "amazon-cloudwatch", "ravion-operator", "ravion-beacon",
    ]);
    assert.equal(
      getTerraformVariable(compiled.module, "logs_excluded_namespaces"),
      '<< module.input.logs_excluded_namespaces != nil ? module.input.logs_excluded_namespaces : ["kube-system", "kube-node-lease", "amazon-cloudwatch", "ravion-operator", "ravion-beacon"] >>',
    );
    assert.equal(findInput(inputs, "public_alb_creation_enabled").default, true);
    assert.equal(inputs.some((input) => input.id === "public_nlb_security_group_ids"), false);
    assert.equal(inputs.some((input) => input.id === "private_nlb_security_group_ids"), false);
    assert.equal(inputs.some((input) => input.id === "amp_region"), false);
    assert.equal(inputs.some((input) => input.id === "beacon_enabled"), false);
    assert.equal(inputs.some((input) => input.id === "beacon_deploy_enabled"), false);
    assert.equal(inputs.some((input) => input.id === "beacon_deploy_namespaces"), false);
    assert.equal(
      getTerraformVariable(compiled.module, "ravion_operator_deploy_enabled"),
      getTerraformVariable(compiled.module, "ravion_operator_enabled"),
    );
    for (const legacyVariable of [
      "beacon_enabled",
      "beacon_deploy_enabled",
      "beacon_deploy_namespaces",
      "beacon_project_id",
      "beacon_environment_id",
      "beacon_aws_account_record_id",
    ]) {
      assert.equal(getTerraformVariable(compiled.module, legacyVariable), undefined);
    }
    for (const sectionId of ["section_ravion_operator", "section_karpenter", "section_external_secrets"]) {
      assert.doesNotMatch(String(findInput(inputs, sectionId).description), /Terraform runner/);
    }
    assert.doesNotMatch(JSON.stringify(compiled), /\bBeacon\b/);

    for (const definitionName of ["rvn-eks-web", "rvn-eks-worker", "rvn-eks-cron"]) {
      const workload = await compileDefinitionFile(
        join(repoRoot, "compute", "eks_service", `${definitionName}-definition.yml`),
      );
      assert.doesNotMatch(JSON.stringify(workload), /\bBeacon\b/, `${definitionName} uses retired Beacon terminology`);
    }

    for (const input of inputs) {
      if (typeof input.description === "string") {
        assert.doesNotMatch(input.description, /on by default/i, `${String(input.id)} repeats its visible default`);
      }
    }
  });

  it("places EKS add-on load balancers below Ravion EKS Management", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);
    const indexOf = (id: string) => inputs.findIndex((input) => input.id === id);

    // Ravion EKS Management ends with its warm capacity settings.
    assert.equal(indexOf("ravion_operator_warm_capacity_enabled"), indexOf("ravion_operator_enabled") + 1);
    assert.equal(indexOf("section_alb"), indexOf("ravion_operator_warm_capacity_memory") + 1);
    assert.ok(indexOf("section_alb") < indexOf("section_nlb"));
    assert.ok(indexOf("section_nlb") < indexOf("aws_load_balancer_controller_chart_version"));
    assert.ok(indexOf("aws_load_balancer_controller_chart_version") < indexOf("section_karpenter"));
  });

  it("keeps EKS section descriptions only for cross-field guidance", async () => {
    const definitions = [
      {
        path: ["compute", "eks", "rvn-eks-cluster-definition.yml"],
        sectionIds: ["section_capacity"],
      },
      {
        path: ["compute", "eks", "addons", "rvn-eks-addons-definition.yml"],
        sectionIds: [
          "section_alb",
          "section_nlb",
          "section_karpenter",
          "section_grafana",
          "section_external_secrets",
        ],
      },
      {
        path: ["compute", "eks_service", "rvn-eks-web-definition.yml"],
        sectionIds: [],
      },
      {
        path: ["compute", "eks_service", "rvn-eks-worker-definition.yml"],
        sectionIds: [],
      },
      {
        path: ["compute", "eks_service", "rvn-eks-cron-definition.yml"],
        sectionIds: [],
      },
    ];

    for (const definition of definitions) {
      const compiled = await compileDefinitionFile(join(repoRoot, ...definition.path));
      const describedSections = getModuleInputs(compiled.module)
        .filter((input) => input.type === "section" && typeof input.description === "string")
        .map((input) => input.id);

      assert.deepEqual(describedSections, definition.sectionIds, `${compiled.type} has redundant section guidance`);
    }
  });

  it("groups EKS add-ons with cluster selection", async () => {
    for (const definitionName of ["rvn-eks-web", "rvn-eks-worker", "rvn-eks-cron"]) {
      const compiled = await compileDefinitionFile(
        join(repoRoot, "compute", "eks_service", `${definitionName}-definition.yml`),
      );
      const inputs = getModuleInputs(compiled.module);
      const clusterIndex = inputs.findIndex((input) => input.id === "cluster");
      const addonsIndex = inputs.findIndex((input) => input.id === "addons");
      const serviceSectionIndex = inputs.findIndex((input) => input.id === "section_service");

      assert.equal(addonsIndex, clusterIndex + 1, `${definitionName} should place add-ons after cluster`);
      assert.ok(addonsIndex < serviceSectionIndex, `${definitionName} should keep add-ons in the cluster section`);
      assert.equal(inputs.some((input) => input.id === "section_addons"), false);
      assert.equal(inputs.some((input) => input.id === "create_namespace"), false);
    }
  });

  it("compiles focused KMS inputs with complete key user ARN validation", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "security", "kms", "rvn-aws-kms-definition.yml"));
    const inputs = getModuleInputs(compiled.module);
    const input = findInput(inputs, "key_user_role_arns");
    const validArns = [
      "arn:aws:iam::123456789012:root",
      "arn:aws-us-gov:iam::123456789012:role/team/application",
      "arn:aws-cn:iam::123456789012:user/developer",
    ];
    const invalidArns = [
      "arn:aws:iam::",
      "arn:aws:iam::12345678901:root",
      "arn:aws:iam::123456789012:role/",
      "arn:aws:iam::123456789012:group/developers",
    ];

    assert.ok(Array.isArray(input.patterns), "key_user_role_arns.patterns should be an array");
    assert.equal(input.patterns.length, 1);
    const validation = assertRecord(input.patterns[0], "key_user_role_arns.patterns[0]");
    const pattern = new RegExp(assertString(validation.pattern));

    for (const arn of validArns) assert.match(arn, pattern, `key_user_role_arns should accept ${arn}`);
    for (const arn of invalidArns) assert.doesNotMatch(arn, pattern, `key_user_role_arns should reject ${arn}`);

    const specializedInputIds = [
      "alias",
      "deletion_window_in_days",
      "description",
      "key_administrator_role_arns",
      "key_configuration",
      "key_rotation_enabled",
      "multi_region_enabled",
      "public_key_reader_role_arns",
      "signer_role_arns",
    ];
    for (const inputId of specializedInputIds) {
      assert.equal(inputs.some((candidate) => candidate.id === inputId), false);
    }

    const specializedTerraformVariables = [
      "alias",
      "deletion_window_in_days",
      "description",
      "key_administrator_role_arns",
      "key_rotation_enabled",
      "key_spec",
      "key_usage",
      "multi_region_enabled",
      "public_key_reader_role_arns",
      "signer_role_arns",
    ];
    for (const variableName of specializedTerraformVariables) {
      assert.equal(getTerraformVariable(compiled.module, variableName), undefined);
    }
  });

  it("compiles ECR defaults and validates repository names and principal ARNs", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "containers", "ecr", "rvn-aws-ecr-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    assert.equal(
      getTerraformVariable(compiled.module, "untagged_image_expiry_days"),
      "<< module.input.untagged_image_expiry_days != nil ? module.input.untagged_image_expiry_days : 14 >>",
    );
    assert.equal(
      getTerraformVariable(compiled.module, "max_tagged_image_count"),
      "<< module.input.max_tagged_image_count != nil ? module.input.max_tagged_image_count : 100 >>",
    );

    const nameInput = findInput(inputs, "name");
    assert.ok(Array.isArray(nameInput.patterns), "name.patterns should be an array");
    const namePatterns = nameInput.patterns.map((validation, index) =>
      new RegExp(assertString(assertRecord(validation, `name.patterns[${index}]`).pattern)),
    );

    for (const name of ["api", "team/api", "my.app_v2-x"]) {
      assert.ok(namePatterns.every((pattern) => pattern.test(name)), `name should accept ${name}`);
    }
    for (const name of ["API", "-api", "api/", "a"]) {
      assert.ok(namePatterns.some((pattern) => !pattern.test(name)), `name should reject ${name}`);
    }

    const principalInput = findInput(inputs, "allowed_pull_principal_arns");
    assert.ok(Array.isArray(principalInput.patterns), "allowed_pull_principal_arns.patterns should be an array");
    assert.equal(principalInput.patterns.length, 1);
    const principalValidation = assertRecord(principalInput.patterns[0], "allowed_pull_principal_arns.patterns[0]");
    const principalPattern = new RegExp(assertString(principalValidation.pattern));
    const validArns = [
      "arn:aws:iam::123456789012:root",
      "arn:aws-us-gov:iam::123456789012:role/team/application",
      "arn:aws-cn:iam::123456789012:user/developer",
    ];
    const invalidArns = [
      "arn:aws:iam::",
      "arn:aws:iam::12345678901:root",
      "arn:aws:iam::123456789012:role/",
      "arn:aws:iam::123456789012:group/developers",
    ];

    for (const arn of validArns) assert.match(arn, principalPattern, `principal ARN should accept ${arn}`);
    for (const arn of invalidArns) assert.doesNotMatch(arn, principalPattern, `principal ARN should reject ${arn}`);
  });

  it("fails when a local token remains after compilation", async () => {
    await assert.rejects(
      compileDefinitionFile(join(fixturesDir, "invalid-local-token.yml")),
      (error) => error instanceof CompileError && error.message.includes("module.stack.source.ref"),
    );
  });

  it("detects include cycles with a readable path chain", async () => {
    await assert.rejects(
      compileDefinitionFile(join(fixturesDir, "invalid-cycle.yml")),
      (error) => error instanceof CompileError && error.message.includes("include cycle detected") && error.message.includes("cycle-a.yml"),
    );
  });

  it("fails when a $with token is embedded in a template string", async () => {
    await assert.rejects(
      compileDefinitionFile(join(fixturesDir, "invalid-with-token.yml")),
      (error) => error instanceof CompileError && error.message.includes("$with tokens must occupy the entire string"),
    );
  });

  it("compiles Railpack inputs and builder object for ECS image builds", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-web-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    assert.deepEqual(getValueOptions(findInput(inputs, "build_source")), ["dockerfile", "railpack", "image_registry", "ecr"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "source_repo")), ["dockerfile", "railpack"]);

    const basePath = findInput(inputs, "source_base_path");
    assert.equal(basePath.label, "Source base path");
    assert.deepEqual(getBuildSourceShowWhen(basePath), ["dockerfile", "railpack"]);

    const railpackVersion = findInput(inputs, "railpack_version");
    assert.equal(railpackVersion.label, "Railpack version");
    assert.equal(getBuildSourceShowWhen(railpackVersion), "railpack");
    assert.deepEqual(railpackVersion.patterns, [
      {
        message: "Leave blank, use latest, a semantic version like 0.29.0, or a v-prefixed version like v0.29.0.",
        pattern: "^(|latest|v?[0-9]+\\.[0-9]+\\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)$",
      },
    ]);

    for (const inputId of ["railpack_install_cmd", "railpack_build_cmd", "railpack_start_cmd"]) {
      assert.equal(getBuildSourceShowWhen(findInput(inputs, inputId)), "railpack");
    }

    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "section_builder_config")), ["dockerfile", "railpack", "nixpacks"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "section_ecr")), ["dockerfile", "railpack", "nixpacks", "ecr"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "ecr_scan_on_push_enabled")), ["dockerfile", "railpack", "nixpacks", "ecr"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "ecr_force_deletion_enabled")), ["dockerfile", "railpack", "nixpacks", "ecr"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "image_start_command")), ["dockerfile", "image_registry", "ecr"]);
    const minTasks = findInput(inputs, "min_tasks");
    const maxTasks = findInput(inputs, "max_tasks");
    const desiredTasks = findInput(inputs, "desired_tasks");
    assert.equal(minTasks.label, "Minimum tasks");
    assert.equal(maxTasks.label, "Maximum tasks");
    assert.equal(desiredTasks.label, "Desired tasks");
    assert.deepEqual(minTasks.moved_from, ["min_capacity"]);
    assert.deepEqual(maxTasks.moved_from, ["max_capacity"]);
    assert.deepEqual(desiredTasks.moved_from, ["desired_count"]);
    assert.equal(minTasks.min, 0);
    assert.equal(maxTasks.min, 0);
    assert.equal(
      getTerraformVariable(compiled.module, "desired_count"),
      "<< module.input.auto_scaling_enabled ? module.input.min_tasks : module.input.desired_tasks >>",
    );
    assert.equal(
      getTerraformVariableAt(compiled.module, "auto_scaling", "min_capacity"),
      "<< module.input.min_tasks >>",
    );
    assert.equal(
      getTerraformVariableAt(compiled.module, "auto_scaling", "max_capacity"),
      "<< module.input.max_tasks >>",
    );
    assert.match(
      assertString(getTerraformVariableAt(compiled.module, "auto_scaling", "scheduled")),
      /"min_capacity": #\.min_tasks != nil \? #\.min_tasks : #\.min_capacity/,
    );
    assert.match(
      assertString(getTerraformVariableAt(compiled.module, "auto_scaling", "scheduled")),
      /"max_capacity": #\.max_tasks != nil \? #\.max_tasks : #\.max_capacity/,
    );

    const build = getModuleBuild(compiled.module);
    assert.equal(
      build.type,
      '<< module.input.build_source == "image_registry" || module.input.build_source == "ecr" ? "disabled" : "image" >>',
    );
    const builder = assertString(build.builder);
    assert.match(builder, /module\.input\.build_source == "railpack"/);
    assert.match(builder, /module\.input\.build_source == "nixpacks"/);
    assert.match(builder, /\{type: "railpack", railpack_version:/);
    assert.match(builder, /install_cmd: module\.input\.railpack_install_cmd/);
    assert.match(builder, /build_cmd: module\.input\.railpack_build_cmd/);
    assert.match(builder, /start_cmd:\s+module\.input\.railpack_start_cmd/);
    assert.match(builder, /cache_from: \{tag: "railpack"\}/);

    const railpackBranch = builder.slice(builder.indexOf('module.input.build_source == "railpack"'), builder.indexOf(': {type: "disabled"}'));
    assert.doesNotMatch(railpackBranch, /nixpacks_/);
    assert.doesNotMatch(railpackBranch, /build_path/);

    const ecrRepositoryCreationEnabled = getTerraformVariable(compiled.module, "ecr_repository_creation_enabled");
    assert.equal(
      ecrRepositoryCreationEnabled,
      '<< module.input.build_source == "dockerfile" || module.input.build_source == "railpack" || module.input.build_source == "nixpacks" || module.input.build_source == "ecr" >>',
    );
  });

  it("wires ECS stop timeout and web request-count autoscaling", async () => {
    for (const file of ["rvn-ecs-web-definition.yml", "rvn-ecs-worker-definition.yml", "rvn-ecs-nlb-definition.yml"]) {
      const compiled = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", file));
      const stopTimeout = findInput(getModuleInputs(compiled.module), "stop_timeout");
      assert.equal(stopTimeout.default, 30);
      assert.equal(stopTimeout.max, 120);
      assert.equal(stopTimeout.min, 2);

      const serialized = JSON.stringify(compiled.module);
      if (file !== "rvn-ecs-web-definition.yml") {
        assert.doesNotMatch(serialized, /request_count_target_value/);
      }
      assert.doesNotMatch(serialized, /"stop_timeout\\?": 30\}/);
      assert.equal(serialized.match(/"stop_timeout\\?": \(module\.input\.stop_timeout != nil \? module\.input\.stop_timeout : 30\)/g)?.length, 2, file);
    }

    const web = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-web-definition.yml"));
    const requestCount = findInput(getModuleInputs(web.module), "request_count_target_value");
    assert.equal(requestCount.required, false);
    assert.equal(requestCount.default, undefined);
    assert.deepEqual(requestCount.show_when, {auto_scaling_enabled: true});

    const autoScaling = assertRecord(getTerraformVariable(web.module, "auto_scaling"), "auto_scaling");
    const targetTracking = autoScaling.target_tracking;
    assert.ok(Array.isArray(targetTracking));
    const requestCountPolicy = targetTracking.find((entry) => typeof entry === "string" && entry.includes("ALBRequestCountPerTarget"));
    assert.ok(requestCountPolicy, "expected an ALBRequestCountPerTarget policy");
    assert.match(requestCountPolicy, /^\.\.\.<< module\.input\.request_count_target_value != nil && module\.input\.deployment_strategy == "rolling" \?\s+\[\{policy_name: "request_count"/);
    assert.match(requestCountPolicy, /: \[\] >>$/);
  });

  it("gates the Lambda ECR repository on build source and seeds image-registry creates from an initial ref", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "lambda", "rvn-lambda-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    const initialImageRef = findInput(inputs, "initial_image_ref");
    assert.equal(initialImageRef.label, "Initial image tag or digest");
    assert.equal(initialImageRef.required, true);
    assert.equal(getBuildSourceShowWhen(initialImageRef), "image_registry");

    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "section_ecr")), ["dockerfile", "nixpacks"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "ecr_scan_on_push_enabled")), ["dockerfile", "nixpacks"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "ecr_force_deletion_enabled")), ["dockerfile", "nixpacks"]);

    assert.equal(
      getTerraformVariable(compiled.module, "ecr_repository_creation_enabled"),
      '<< module.input.lambda_type != "edge" && module.input.package_type == "Image" && module.input.build_source != "image_registry" >>',
    );

    const imageUri = assertString(getTerraformVariable(compiled.module, "image_uri"));
    assert.match(imageUri, /module\.input\.build_source == "image_registry"/);
    assert.match(imageUri, /module\.input\.initial_image_ref contains "sha256:"/);
    assert.match(imageUri, /module\.input\.image_repository \+ "@" \+ module\.input\.initial_image_ref/);
    assert.match(imageUri, /module\.input\.image_repository \+ ":" \+ module\.input\.initial_image_ref/);
  });

  it("compiles Railpack inputs and builder object for static builds", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "hosting", "static_site", "rvn-aws-static-definition.yml"));
    const inputs = getModuleInputs(compiled.module);

    assert.deepEqual(getValueOptions(findInput(inputs, "build_source")), ["railpack", "dockerfile", "s3_directory"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "source_repo")), ["dockerfile", "railpack", "nixpacks"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "output_directory")), ["dockerfile", "railpack", "nixpacks"]);
    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "build_environment_variables")), ["dockerfile", "railpack", "nixpacks"]);

    for (const inputId of ["railpack_version", "railpack_install_cmd", "railpack_build_cmd"]) {
      assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, inputId)), ["railpack", "nixpacks"]);
    }
    assert.equal(inputs.some((input) => input.id === "railpack_start_cmd"), false);

    const build = getModuleBuild(compiled.module);
    const builder = assertString(build.builder);
    assert.match(builder, /module\.input\.build_source == "railpack"/);
    assert.match(builder, /module\.input\.build_source == "nixpacks"/);
    assert.match(builder, /\{type: "railpack", railpack_version:/);
    assert.match(builder, /install_cmd: module\.input\.railpack_install_cmd/);
    assert.match(builder, /build_cmd: module\.input\.railpack_build_cmd/);
    assert.match(builder, /output_directory: module\.input\.output_directory/);
    assert.doesNotMatch(builder, /start_cmd/);
    assert.doesNotMatch(builder, /cache_from: \{tag: "railpack"\}/);
  });

  it("sends a cleared public ALB web ACL ARN as nil so the WAF association stays off", async () => {
    const [alb, cluster, addons] = await Promise.all([
      compileDefinitionFile(join(repoRoot, "networking", "alb", "rvn-aws-alb-definition.yml")),
      compileDefinitionFile(join(repoRoot, "compute", "ecs_cluster", "rvn-ecs-cluster-definition.yml")),
      compileDefinitionFile(join(repoRoot, "compute", "eks", "addons", "rvn-eks-addons-definition.yml")),
    ]);

    assert.equal(getTerraformVariable(alb.module, "web_acl_arn"), "<< module.input.web_acl_arn || nil >>");
    for (const compiled of [cluster, addons]) {
      assert.equal(
        getTerraformVariable(compiled.module, "public_alb_web_acl_arn"),
        "<< module.input.public_alb_web_acl_arn || nil >>",
      );
    }
  });

  it("compiles primary ALB certificate references, additional SNI certificates, and visibility-aware ingress defaults", async () => {
    const [alb, cluster] = await Promise.all([
      compileDefinitionFile(join(repoRoot, "networking", "alb", "rvn-aws-alb-definition.yml")),
      compileDefinitionFile(join(repoRoot, "compute", "ecs_cluster", "rvn-ecs-cluster-definition.yml")),
    ]);
    const albInputs = getModuleInputs(alb.module);

    assert.equal(findInput(albInputs, "internal_load_balancer_enabled").label, "Internal load balancer");
    assert.equal(findInput(albInputs, "http_listener_enabled").label, "HTTP");
    assert.equal(findInput(albInputs, "https_listener_enabled").label, "HTTPS");
    assert.ok(findInput(albInputs, "http_listener_port"));
    assert.ok(findInput(albInputs, "https_listener_port"));

    const certificate = findInput(albInputs, "certificate");
    assert.equal(certificate.type, "$ref:rvn-acm-certificate");
    assert.equal(certificate.required, true);
    assert.deepEqual(certificate.show_when, { https_listener_enabled: true });
    const certificateMappedInputs = certificate.mapped_inputs;
    assert.ok(Array.isArray(certificateMappedInputs), "certificate.mapped_inputs should be an array");
    const certificateArns = assertRecord(certificateMappedInputs[0], "certificate ARN mapped input");
    assert.equal(certificateArns.id, "certificate_arns");
    assert.equal(certificateArns.type, "string_array");
    assert.deepEqual(certificateArns.default, ["<<ref.stack.output.certificate_arn>>"]);
    const additionalCertificateArns = findInput(albInputs, "additional_certificate_arns");
    assert.equal(additionalCertificateArns.type, "string_array");
    assert.deepEqual(additionalCertificateArns.default, []);
    assert.deepEqual(additionalCertificateArns.show_when, { https_listener_enabled: true });

    const clusterInputs = getModuleInputs(cluster.module);
    for (const [inputId, mappedInputId, additionalInputId] of [
      ["public_alb_certificate", "public_alb_certificate_arns", "public_alb_additional_certificate_arns"],
      ["private_alb_certificate", "private_alb_certificate_arns", "private_alb_additional_certificate_arns"],
    ]) {
      const clusterCertificate = findInput(clusterInputs, inputId);
      assert.equal(clusterCertificate.type, "$ref:rvn-acm-certificate");
      const mappedInputs = clusterCertificate.mapped_inputs;
      assert.ok(Array.isArray(mappedInputs), `${inputId}.mapped_inputs should be an array`);
      const mappedInput = assertRecord(mappedInputs[0], `${inputId} ARN mapped input`);
      assert.equal(mappedInput.id, mappedInputId);
      assert.equal(mappedInput.type, "string_array");
      assert.deepEqual(findInput(clusterInputs, additionalInputId).default, []);
    }

    assert.match(
      assertString(getTerraformVariable(alb.module, "certificate_arns")),
      /concat\(module\.input\.additional_certificate_arns/,
    );
    assert.match(
      assertString(getTerraformVariable(cluster.module, "public_alb_certificate_arns")),
      /concat\(module\.input\.public_alb_additional_certificate_arns/,
    );
    assert.match(
      assertString(getTerraformVariable(cluster.module, "private_alb_certificate_arns")),
      /concat\(module\.input\.private_alb_additional_certificate_arns/,
    );

    const ipv4Ingress = assertString(getTerraformVariable(alb.module, "ingress_cidr_blocks"));
    assert.match(ipv4Ingress, /ingress_cidr_blocks != nil/);
    assert.doesNotMatch(ipv4Ingress, /ingress_cidr_blocks != \[\]/);
    assert.match(ipv4Ingress, /internal_load_balancer_enabled/);
    assert.match(ipv4Ingress, /10\.0\.0\.0\/8/);
    assert.match(ipv4Ingress, /0\.0\.0\.0\/0/);

    const ipv6Ingress = assertString(getTerraformVariable(alb.module, "ingress_ipv6_cidr_blocks"));
    assert.match(ipv6Ingress, /internal_load_balancer_enabled \? \[\]/);
    assert.match(ipv6Ingress, /::\/0/);

    const ui = assertRecord(alb.module.ui, "module.ui");
    const links = assertString(ui.links);
    assert.match(links, /https_listener_enabled/);
    assert.match(links, /http_listener_enabled/);
    assert.match(links, /stack\.output\.alb_dns_name/);
  });

  it("compiles UI links for every module domain", async () => {
    const [ecsWeb, eksWeb, cloudfront, staticSite] = await Promise.all([
      compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-web-definition.yml")),
      compileDefinitionFile(join(repoRoot, "compute", "eks_service", "rvn-eks-web-definition.yml")),
      compileDefinitionFile(join(repoRoot, "cdn", "cloudfront", "rvn-cloudfront-definition.yml")),
      compileDefinitionFile(join(repoRoot, "hosting", "static_site", "rvn-aws-static-definition.yml")),
    ]);

    const ecsLinks = assertString(assertRecord(ecsWeb.module.ui, "ECS web module.ui").links);
    const eksLinks = assertString(assertRecord(eksWeb.module.ui, "EKS web module.ui").links);
    const cloudfrontLinks = assertString(assertRecord(cloudfront.module.ui, "CloudFront module.ui").links);
    const staticSiteLinks = assertString(assertRecord(staticSite.module.ui, "static-site module.ui").links);

    assert.match(ecsLinks, /stack\.output\.ravion_domain_fqdns/);
    assert.match(eksLinks, /stack\.output\.ravion_domain_fqdns/);
    assert.match(cloudfrontLinks, /stack\.output\.distribution_domains\.main/);
    assert.match(cloudfrontLinks, /stack\.output\.distribution_domain_name/);
    assert.doesNotMatch(cloudfrontLinks, /module\.input\.(managed_domains|distribution_aliases)/);
    assert.match(staticSiteLinks, /stack\.output\.domains/);
    assert.match(staticSiteLinks, /stack\.output\.primary_domain/);
    assert.doesNotMatch(staticSiteLinks, /module\.input\.(domains|distribution_aliases)/);
  });

  it("compiles EC2 service load balancer source choices", async () => {
    const compiled = await compileDefinitionFile(
      join(repoRoot, "compute", "ec2_service", "rvn-ec2-service-definition.yml"),
    );
    const inputs = getModuleInputs(compiled.module);

    assert.equal(compiled.type, "rvn-ec2-service");
    assert.deepEqual(
      inputs.filter((input) => input.type === "section").map((input) => input.id),
      [
        "section_service",
        "section_build",
        "section_dockerfile",
        "section_railpack",
        "section_deployment",
        "section_web",
        "section_routing",
        "section_health",
        "section_storage",
        "section_scaling",
        "section_app_config",
        "section_networking",
        "section_builder_config",
        "section_ecr",
        "section_logging",
        "section_advanced",
      ],
    );

    for (const inputId of [
      "deployment_concurrency_max",
      "deployment_errors_max",
      "target_group_slow_start",
      "target_group_stickiness_type",
      "target_group_stickiness_cookie_name",
      "health_check_grace_period",
      "direct_access_cidr_blocks",
      "data_volume_creation_enabled",
      "min_instances",
      "max_instances",
      "cpu_autoscaling_enabled",
      "ecr_scan_on_push_enabled",
    ]) {
      assert.ok(findInput(inputs, inputId), `expected EC2 service input ${inputId}`);
    }

    assert.deepEqual(getBuildSourceShowWhen(findInput(inputs, "section_builder_config")), ["dockerfile", "railpack"]);
    assert.deepEqual(findInput(inputs, "deploy_source_base_path").show_when, {
      deploy_type: "manual",
      deploy_source_repo: { not: "" },
    });
    assert.equal(inputs.some((input) => input.id === "min_size" || input.id === "max_size"), false);
    assert.equal(findInput(inputs, "min_instances").label, "Minimum instances");
    assert.equal(findInput(inputs, "max_instances").label, "Maximum instances");
    assert.equal(getTerraformVariable(compiled.module, "min_size"), "<< module.input.min_instances >>");
    assert.equal(getTerraformVariable(compiled.module, "max_size"), "<< module.input.max_instances >>");
    assert.equal(inputs.some((input) => input.id === "autoscaling_group_generated_name_enabled"), false);
    assert.equal(getTerraformVariable(compiled.module, "autoscaling_group_generated_name_enabled"), undefined);
    assert.equal(getTerraformVariable(compiled.module, "...overrides"), "<< module.input.advanced_terraform_variables >>");

    const imageRef = findInput(getDeployInputs(compiled.module), "image_ref");
    assert.deepEqual(imageRef.patterns, [
      {
        message: "Image tags and digests must not contain whitespace.",
        pattern: "^\\S+$",
      },
    ]);

    const loadBalancerSource = findInput(inputs, "load_balancer_source");
    assert.equal(loadBalancerSource.default, "standalone_alb");
    assert.equal(loadBalancerSource.immutable, true);
    assert.deepEqual(getValueOptions(loadBalancerSource), ["standalone_alb", "ecs_cluster"]);
      assert.deepEqual(loadBalancerSource.show_when, { http_traffic_enabled: true });

    const standaloneAlb = findInput(inputs, "alb");
    assert.equal(standaloneAlb.required, true);
    assert.deepEqual(standaloneAlb.show_when, {
      http_traffic_enabled: true,
      load_balancer_source: "standalone_alb",
    });
    const standaloneMappedInputs = standaloneAlb.mapped_inputs;
    assert.ok(Array.isArray(standaloneMappedInputs), "alb.mapped_inputs should be an array");
    assert.ok(
      standaloneMappedInputs.some((input) => assertRecord(input, "ALB mapped input").id === "alb_arn_suffix"),
      "expected standalone ALB ARN suffix mapping",
    );

    const ecsCluster = findInput(inputs, "ecs_cluster");
    assert.equal(ecsCluster.required, true);
    assert.equal(ecsCluster.immutable, true);
    assert.deepEqual(ecsCluster.show_when, {
      http_traffic_enabled: true,
      load_balancer_source: "ecs_cluster",
    });
    const clusterMappedInputs = ecsCluster.mapped_inputs;
    assert.ok(Array.isArray(clusterMappedInputs), "ecs_cluster.mapped_inputs should be an array");
    const clusterMappedInputIds = clusterMappedInputs.map((input) => assertRecord(input, "ECS cluster mapped input").id);
    for (const inputId of [
      "public_alb_http_listener_arn",
      "public_alb_https_listener_arn",
      "public_alb_security_group_id",
      "public_alb_arn_suffix",
      "private_alb_http_listener_arn",
      "private_alb_https_listener_arn",
      "private_alb_security_group_id",
      "private_alb_arn_suffix",
    ]) {
      assert.ok(clusterMappedInputIds.includes(inputId), `expected ECS cluster mapping ${inputId}`);
    }

    const clusterAlbVisibility = findInput(inputs, "ecs_cluster_alb_visibility");
    assert.equal(clusterAlbVisibility.default, "public");
    assert.equal(clusterAlbVisibility.immutable, undefined);
    assert.deepEqual(getValueOptions(clusterAlbVisibility), ["public", "private"]);
    assert.deepEqual(clusterAlbVisibility.show_when, {
      http_traffic_enabled: true,
      load_balancer_source: "ecs_cluster",
    });
    const loadBalancerAttachment = assertRecord(
      getTerraformVariable(compiled.module, "load_balancer_attachment"),
      "load_balancer_attachment",
    );
    const listenerRules = loadBalancerAttachment.listener_rules;
    assert.equal(loadBalancerAttachment.creation_enabled, "<< module.input.http_traffic_enabled >>");
    assert.ok(Array.isArray(listenerRules) && listenerRules.length === 1, "load balancer attachment should have one listener rule");
    const listenerArn = assertString(assertRecord(listenerRules[0], "listener rule").listener_arn);
    assert.match(listenerArn, /load_balancer_source == "standalone_alb"/);
    assert.match(listenerArn, /alb_https_listener_arn \|\| module\.input\.alb_http_listener_arn/);
    assert.match(listenerArn, /ecs_cluster_alb_visibility == "public"/);
    assert.match(listenerArn, /public_alb_https_listener_arn \|\| module\.input\.public_alb_http_listener_arn/);
    assert.match(listenerArn, /private_alb_https_listener_arn \|\| module\.input\.private_alb_http_listener_arn/);

    const targetGroup = assertRecord(loadBalancerAttachment.target_group, "load_balancer_attachment.target_group");
    assert.equal(targetGroup.slow_start, "<< module.input.target_group_slow_start >>");
    const stickiness = assertString(targetGroup.stickiness);
    assert.match(stickiness, /module\.input\.target_group_stickiness_type/);
    assert.match(stickiness, /module\.input\.target_group_stickiness_cookie_name/);

    const loadBalancerSecurityGroupId = assertString(
      getTerraformVariable(compiled.module, "load_balancer_security_group_id"),
    );
    assert.match(loadBalancerSecurityGroupId, /load_balancer_source == "standalone_alb"/);
    assert.match(loadBalancerSecurityGroupId, /alb_security_group_id/);
    assert.match(loadBalancerSecurityGroupId, /public_alb_security_group_id/);
    assert.match(loadBalancerSecurityGroupId, /private_alb_security_group_id/);

    const ecrRepositoryCreationEnabled = assertString(
      getTerraformVariable(compiled.module, "ecr_repository_creation_enabled"),
    );
    assert.match(ecrRepositoryCreationEnabled, /module\.input\.deploy_type == "container"/);
    assert.equal(
      getTerraformVariable(compiled.module, "ecr_scan_on_push_enabled"),
      "<< module.input.ecr_scan_on_push_enabled >>",
    );
    assert.equal(
      getTerraformVariable(compiled.module, "health_check_grace_period"),
      "<< module.input.health_check_grace_period >>",
    );
    assert.match(
      assertString(getTerraformVariable(compiled.module, "direct_access_cidr_blocks")),
      /module\.input\.http_traffic_enabled/,
    );
    assert.equal(
      getTerraformVariable(compiled.module, "public_ip_assignment_enabled"),
      "<< module.input.private_subnet_placement_enabled ? false : true >>",
    );
    assert.equal(
      getTerraformVariable(compiled.module, "data_volume_creation_enabled"),
      "<< module.input.data_volume_creation_enabled >>",
    );
    assert.match(
      assertString(getTerraformVariable(compiled.module, "deploy_health_check_path")),
      /module\.input\.health_check_path/,
    );
    assert.match(
      assertString(getTerraformVariable(compiled.module, "container_start_command")),
      /module\.input\.container_start_command/,
    );

    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    assert.equal(deploy.timeout, 86400);
    assert.deepEqual(deploy.concurrency, { queue_overflow: "oldest", queue_size: 1 });
    assert.deepEqual(deploy.strategy, {
      type: "rolling",
      concurrency_max: "<< module.input.deployment_concurrency_max >>",
      errors_max: "<< module.input.deployment_errors_max >>",
    });

    const ui = assertRecord(compiled.module.ui, "module.ui");
    const metrics = assertString(ui.metrics);
    assert.match(metrics, /module\.input\.http_traffic_enabled/);
    assert.match(metrics, /GroupDesiredCapacity/);
    assert.match(metrics, /GroupInServiceInstances/);
    assert.match(metrics, /LoadBalancer:/);
    assert.match(metrics, /TargetGroup:/);
    assert.match(metrics, /HTTPCode_Target_4XX_Count/);
    assert.match(metrics, /UnHealthyHostCount/);
    assert.doesNotMatch(metrics, /namespace:"AWS\/EC2"/);
  });

  it("defaults every build module to automatic sandbox sizing with a fixed-size opt-out", async () => {
    const definitions = (await compileAllDefinitions(repoRoot)).filter(({ module }) => module.build);
    assert.deepEqual(definitions.map(({ type }) => type).sort(), [
      "rvn-aws-static", "rvn-ec2-service", "rvn-ecs-jobs", "rvn-ecs-nlb", "rvn-ecs-web", "rvn-ecs-worker",
      "rvn-eks-cron", "rvn-eks-web", "rvn-eks-worker", "rvn-lambda",
    ]);

    for (const { type, module } of definitions) {
      const inputs = getModuleInputs(module);
      const automatic = findInput(inputs, "build_auto_sizing_enabled");
      assert.equal(automatic.type, "boolean", type);
      assert.equal(automatic.default, true, type);
      const automaticShowWhen = assertRecord(automatic.show_when, "automatic sizing visibility");
      assert.equal(automaticShowWhen.build_capacity_type, "sandbox", type);
      assert.deepEqual(automaticShowWhen.build_source, getBuildSourceShowWhen(findInput(inputs, "build_capacity_type")), type);

      const infrastructure = assertRecord(getModuleBuild(module).infrastructure, "build infrastructure");
      const evaluate = (key: string, input: Record<string, unknown>): unknown => {
        const expression = assertString(infrastructure[key]);
        assert.ok(expression.startsWith("<< ") && expression.endsWith(" >>"));
        return new Function("module", "nil", "return " + expression.slice(3, -3))({ input }, null);
      };
      const fixedSizes = { cpu: 6, memory: 12, disk: 80 };
      for (const [resource, fixedSize] of Object.entries(fixedSizes)) {
        const field = findInput(inputs, `build_${resource}`);
        assert.equal(field.type, "number", type);
        assert.deepEqual(field.show_when, { ...automaticShowWhen, build_auto_sizing_enabled: false }, type);
        const manual = {
          build_capacity_type: "sandbox", build_auto_sizing_enabled: false,
          build_cpu: fixedSizes.cpu, build_memory: fixedSizes.memory, build_disk: fixedSizes.disk,
        };
        assert.equal(evaluate(resource, manual), fixedSize, `${type}: fixed ${resource}`);
        for (const enabled of [true, null, undefined]) {
          assert.equal(evaluate(resource, { ...manual, build_auto_sizing_enabled: enabled }), "auto", `${type}: auto ${resource}`);
          assert.equal(evaluate(resource, {
            build_capacity_type: "sandbox", build_auto_sizing_enabled: enabled,
            build_cpu: null, build_memory: null, build_disk: null,
          }), "auto", `${type}: hidden ${resource}`);
        }
        for (const capacity of ["ec2", "ec2-spot"]) {
          for (const enabled of [true, false, null]) {
            assert.equal(evaluate(resource, { ...manual, build_capacity_type: capacity, build_auto_sizing_enabled: enabled }), null, `${type}: ${capacity} ${resource}`);
          }
        }
      }
      assert.equal(evaluate("disk", { build_capacity_type: "sandbox", build_auto_sizing_enabled: false }), null, type);
      assert.equal(evaluate("disk", { build_capacity_type: "sandbox", build_auto_sizing_enabled: false, build_disk: null }), null, type);
      for (const interruptible of [true, false]) {
        const input = { build_capacity_type: "sandbox", build_auto_sizing_enabled: true, build_interruptible_enabled: interruptible };
        assert.equal(evaluate("interruptible", input), interruptible, type);
        assert.equal(evaluate("disk_cache", input), "auto", type);
        assert.equal(evaluate("cpu", input), "auto", type);
        assert.equal(evaluate("memory", input), "auto", type);
        assert.equal(evaluate("disk", input), "auto", type);
      }
      for (const capacity of ["ec2", "ec2-spot"]) {
        const input = { build_capacity_type: capacity, build_instance_type: "c7a.4xlarge", build_ami_id: "ami-custom" };
        assert.equal(evaluate("instance_size", input), "c7a.4xlarge", type);
        assert.equal(evaluate("ami", input), "ami-custom", type);
        assert.equal(evaluate("interruptible", input), null, type);
        assert.equal(evaluate("disk_cache", input), null, type);
      }
    }
  });

  it("propagates shared build input guidance to every consumer", async () => {
    const definitionPaths = [
      ["compute", "ec2_service", "rvn-ec2-service-definition.yml"],
      ["compute", "ecs_service", "rvn-ecs-nlb-definition.yml"],
      ["compute", "ecs_service", "rvn-ecs-web-definition.yml"],
      ["compute", "ecs_service", "rvn-ecs-worker-definition.yml"],
      ["compute", "eks_service", "rvn-eks-cron-definition.yml"],
      ["compute", "eks_service", "rvn-eks-web-definition.yml"],
      ["compute", "eks_service", "rvn-eks-worker-definition.yml"],
      ["compute", "lambda", "rvn-lambda-definition.yml"],
      ["hosting", "static_site", "rvn-aws-static-definition.yml"],
    ];
    const definitions = await Promise.all(definitionPaths.map((path) => compileDefinitionFile(join(repoRoot, ...path))));

    for (const definition of definitions) {
      const inputs = getModuleInputs(definition.module);
      assert.equal(
        findInput(inputs, "source_repo").description,
        undefined,
        `${definition.type} should not repeat the Git repository label in a description`,
      );
      const buildEnvironmentVariables = findInput(inputs, "build_environment_variables");
      assert.deepEqual(
        JSON.parse(assertString(buildEnvironmentVariables.placeholder)),
        {
          NODE_ENV: "production",
          API_URL: { from_parameter_store: "my-secret" },
          NPM_TOKEN: { from_secrets_manager: "arn:..." },
        },
        `${definition.type} should demonstrate the supported build secret reference keys`,
      );
      if (definition.type === "rvn-ecs-web") {
        const build = getModuleBuild(definition.module);
        assert.equal(build.environment_variables, "<< module.input.build_environment_variables >>");
        assert.match(
          assertString(build.builder),
          /inject_env_variables_in_dockerfile:\s+module\.input\.dockerfile_environment_variable_injection_enabled/,
        );
      }

      const builderType = findInput(inputs, "build_capacity_type");
      assert.equal(
        builderType.description,
        "Sandbox starts fastest. EC2 spot costs less but may wait for capacity or be interrupted.",
        `${definition.type} should include shared builder guidance`,
      );
      assert.equal(builderType.default, "sandbox", `${definition.type} should default to sandbox builds`);
      assert.equal(findInput(inputs, "build_cpu").default, 14, `${definition.type} should retain the manual CPU default`);
      assert.equal(findInput(inputs, "build_memory").default, 28, `${definition.type} should retain the manual memory default`);
      const builderOptions = builderType.values;
      assert.ok(Array.isArray(builderOptions), `${definition.type} builder type should have values`);
      assert.deepEqual(
        builderOptions.map((option) => {
          const value = assertRecord(option, `${definition.type} builder option`);
          return [value.value, value.label, value.description];
        }),
        [
          [
            "sandbox",
            "Sandbox",
            "Runs builds in microVMs on warm hosts.",
          ],
          ["ec2", "EC2", "Use on-demand capacity for predictable availability without Spot interruption."],
          ["ec2-spot", "EC2 spot", "Use lower-cost Spot capacity that can wait for capacity or be interrupted by AWS."],
        ],
      );
      for (const removedInputId of [
        "build_infrastructure_type",
        "build_instance_size",
        "build_ami",
        "dockerfile_inject_env_variables",
      ]) {
        assert.equal(inputs.some((input) => input.id === removedInputId), false);
      }
      assert.equal(
        findInput(inputs, "build_default_policies_enabled").collapsible,
        true,
        `${definition.type} should keep default build policies in collapsible builder settings`,
      );
    }

    for (const definition of definitions.filter((candidate) => candidate.type !== "rvn-lambda")) {
      const inputs = getModuleInputs(definition.module);
      assert.equal(
        findInput(inputs, "railpack_install_cmd").description,
        "Blank uses Railpack's detected command.",
      );
      assert.equal(
        findInput(inputs, "railpack_build_cmd").description,
        "Blank uses Railpack's detected command.",
      );
    }
  });

  it("compiles rolling ECS NLB services with per-listener configuration", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-nlb-definition.yml"));
    const listeners = findInput(getModuleInputs(compiled.module), "listeners");
    const itemInputs = listeners.item_inputs;
    assert.ok(Array.isArray(itemInputs), "listeners.item_inputs should be an array");

    const tlsCertificate = findInput(
      itemInputs.map((input) => assertRecord(input, "listeners.item_inputs[]")),
      "tls_certificate",
    );
    assert.equal(tlsCertificate.type, "$ref:rvn-acm-certificate");
    assert.deepEqual(tlsCertificate.show_when, { listener_protocol: "TLS" });

    const loadBalancerAttachment = assertRecord(
      getTerraformVariable(compiled.module, "load_balancer_attachment"),
      "load_balancer_attachment",
    );
    const nlbListeners = assertString(loadBalancerAttachment.nlb_listeners);
    assert.match(nlbListeners, /map\(module\.input\.listeners/);
    assert.match(nlbListeners, /#\.tls_certificate_arn/);

    const deploy = assertRecord(compiled.module.deploy, "module.deploy");
    assert.ok(deploy.strategy && typeof deploy.strategy === "object");
    assert.equal(Reflect.get(deploy.strategy, "type"), "rolling");
    assert.deepEqual(deploy.infrastructure, {
      ecs_cluster_arn: "<<stack.output.service_cluster>>",
      ecs_service_arn: "<<stack.output.service_arn>>",
    });

    const taskDefinition = assertRecord(deploy.task_definition, "module.deploy.task_definition");
    const containerDefinitions = assertString(taskDefinition.container_definitions);
    assert.match(containerDefinitions, /port_mappings": map\(module\.input\.listeners/);
    assert.doesNotMatch(containerDefinitions, /module\.input\.container_port/);
  });

  it("compiles per-service target group cross-zone load balancing on rvn-ecs-nlb", async () => {
    const compiled = await compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-nlb-definition.yml"));
    const crossZone = findInput(getModuleInputs(compiled.module), "cross_zone_load_balancing");
    assert.equal(crossZone.type, "string");
    assert.equal(crossZone.collapsible, true);
    assert.equal(crossZone.default, "use_load_balancer_configuration");
    assert.deepEqual(crossZone.values, [
      { label: "Use load balancer setting", value: "use_load_balancer_configuration" },
      { label: "Enabled", value: "true" },
      { label: "Disabled", value: "false" },
    ]);

    const loadBalancerAttachment = assertRecord(
      getTerraformVariable(compiled.module, "load_balancer_attachment"),
      "load_balancer_attachment",
    );
    const targetGroup = assertRecord(loadBalancerAttachment.target_group, "load_balancer_attachment.target_group");
    assert.equal(targetGroup.load_balancing_cross_zone_enabled, "<< module.input.cross_zone_load_balancing >>");
  });
});

describe("ECS jobs", () => {
  const definition = "compute/ecs_service/rvn-ecs-jobs-definition.yml";

  it("keeps the service idle: no tasks, scaling, load balancer or service alarms", async () => {
    const { module } = await compileDefinitionFile(join(repoRoot, definition));
    assert.equal(getTerraformVariable(module, "desired_count"), 0);
    assert.deepEqual(getTerraformVariable(module, "auto_scaling"), { enabled: false, min_capacity: 0, max_capacity: 0 });
    assert.equal(getTerraformVariable(module, "load_balancer_attachment"), null);
    assert.equal(getTerraformVariable(module, "cloudwatch_alarms_creation_enabled"), false);
  });

  it("maps each configured job to a schedule, timeout, retry, concurrency and ECS command override", async () => {
    const { module } = await compileDefinitionFile(join(repoRoot, definition));
    const mapJobs = compileJobsExpression(assertString(module.jobs));
    const stack = { output: { container_name: "app" } };

    assert.deepEqual(mapJobs({ jobs: [{ id: "report", name: "Report", command: ["bin/report"], schedule: "0 6 * * *" }] }, stack), [
      {
        id: "report",
        name: "Report",
        enabled: true,
        schedule: { cron: "0 6 * * *", timezone: "UTC" },
        timeout: 1800,
        retry: { max_attempts: 1 },
        concurrency: { limit: 1 },
        target: { type: "aws:ecs", overrides: { container_overrides: [{ name: "app", command: ["bin/report"] }] } },
      },
    ]);

    // Explicit zero and false values are kept, not replaced by defaults.
    const [explicit] = mapJobs(
      {
        jobs: [{
          id: "sync", name: "Sync", command: ["sync"], enabled: false, schedule: "@hourly", timezone: "Europe/Berlin",
          timeout_minutes: 0, retries: 0, concurrency: 0,
        }],
      },
      stack,
    );
    assert.equal(explicit.enabled, false);
    assert.deepEqual(explicit.schedule, { cron: "@hourly", timezone: "Europe/Berlin" });
    assert.equal(explicit.timeout, 0);
    assert.deepEqual(explicit.retry, { max_attempts: 1 });
    assert.deepEqual(explicit.concurrency, { limit: 0 });

    // A job with no schedule (or a cleared one) runs only on demand.
    assert.equal(mapJobs({ jobs: [{ id: "once", name: "Once", command: ["x"] }] }, stack)[0].schedule, null);
    assert.equal(mapJobs({ jobs: [{ id: "once", name: "Once", command: ["x"], schedule: "" }] }, stack)[0].schedule, null);
    assert.deepEqual(mapJobs({ jobs: [{ id: "r", name: "R", command: ["x"], retries: 2, timeout_minutes: 1.5 }] }, stack)[0], {
      ...mapJobs({ jobs: [{ id: "r", name: "R", command: ["x"] }] }, stack)[0],
      retry: { max_attempts: 3 },
      timeout: 90,
    });

    assert.deepEqual(mapJobs({ jobs: [] }, stack), []);
    assert.deepEqual(mapJobs({}, stack), []);
  });
});

describe("ECS service CPU and memory units", () => {
  const definitions = [
    "compute/ecs_service/rvn-ecs-web-definition.yml",
    "compute/ecs_service/rvn-ecs-worker-definition.yml",
    "compute/ecs_service/rvn-ecs-nlb-definition.yml",
  ];

  for (const definition of definitions) {
    it(`takes pre-deploy, post-deploy, and sidecar CPU in vCPU and memory in GB in ${definition}`, async () => {
      const { module } = await compileDefinitionFile(join(repoRoot, definition));
      const inputs = getModuleInputs(module);
      for (const phase of ["pre", "post"]) {
        assert.equal(findInput(inputs, `${phase}_deploy_cpu`).type, "string");
        assert.equal(findInput(inputs, `${phase}_deploy_memory`).type, "string");
      }

      const deploy = assertRecord(module.deploy, "module.deploy");
      for (const phase of ["pre", "post"]) {
        const expression = assertString(deploy[`${phase}_deploy`]);
        assert.match(expression, new RegExp(`int\\(float\\(module\\.input\\.${phase}_deploy_cpu\\) \\* 1024\\)`));
        assert.match(expression, new RegExp(`int\\(float\\(module\\.input\\.${phase}_deploy_memory\\) \\* 1024\\)`));
      }

      const sidecarInputs = findInput(inputs, "sidecars").item_inputs as Record<string, unknown>[];
      for (const id of ["cpu", "memory", "memory_reservation"]) {
        assert.equal(sidecarInputs.find((input) => input.id === id)?.type, "string");
      }
      const taskDefinition = assertRecord(deploy.task_definition, "module.deploy.task_definition");
      const containerDefinitions = assertString(taskDefinition.container_definitions);
      assert.match(containerDefinitions, /"cpu": \(#\.cpu \? int\(float\(#\.cpu\) \* 1024\) : nil\)/);
      assert.match(containerDefinitions, /"memory":\s+\(#\.memory \? int\(float\(#\.memory\) \* 1024\) : nil\)/);
      assert.match(
        containerDefinitions,
        /"memory_reservation":\s+\(#\.memory_reservation \? int\(float\(#\.memory_reservation\) \* 1024\) : nil\)/,
      );
    });
  }
});

describe("monitoring defaults", () => {
  const definitions = [
    "networking/alb/rvn-aws-alb-definition.yml",
    "compute/ecs_cluster/rvn-ecs-cluster-definition.yml",
    "compute/ecs_service/rvn-ecs-web-definition.yml",
    "compute/ecs_service/rvn-ecs-worker-definition.yml",
    "compute/ecs_service/rvn-ecs-nlb-definition.yml",
  ];

  for (const definition of definitions) {
    it(`enables alarms by default in ${definition}`, async () => {
      const { module } = await compileDefinitionFile(join(repoRoot, definition));
      const inputs = getModuleInputs(module);
      const toggle = findInput(inputs, "cloudwatch_alarms_creation_enabled");
      assert.equal(toggle.default, true);
      assert.equal(toggle.type, "boolean");
      const variable = definition.includes("ecs_cluster")
        ? "alb_cloudwatch_alarms_creation_enabled"
        : "cloudwatch_alarms_creation_enabled";
      assert.equal(getTerraformVariable(module, variable), "<< module.input.cloudwatch_alarms_creation_enabled >>");
    });
  }

  for (const definition of definitions.filter((path) => path.includes("ecs_"))) {
    it(`offers supported retention periods in ${definition}`, async () => {
      const { module } = await compileDefinitionFile(join(repoRoot, definition));
      const retention = findInput(getModuleInputs(module), "log_retention_days");
      assert.deepEqual(getValueOptions(retention), [
        0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365,
        400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653,
      ]);
      if (definition.includes("ecs_service")) {
        assert.equal(retention.required, false);
        assert.equal(retention.default, undefined);
        assert.match(assertString(getTerraformVariable(module, "log_retention_days")), /module.input.log_retention_days != nil/);
      }
    });
  }
});

describe("Terraform stack input order", () => {
  it("places Git workflow after all stack variables and before the IaC tool", async () => {
    const { module } = await compileDefinitionFile(join(repoRoot, "stack", "terraform", "rvn-stack-definition.yml"));
    const ids = getModuleInputs(module).map((input) => input.id);
    const start = ids.indexOf("section_inputs");
    assert.ok(start >= 0);
    assert.deepEqual(ids.slice(start, start + 9), [
      "section_inputs",
      "terraform_variable_files",
      "tf_variables",
      "env_variables",
      "section_git_workflow",
      "pull_request_runs",
      "primary_branch_runs",
      "primary_branch_autoapprove_enabled",
      "section_iac",
    ]);
  });
});

describe("Terraform runner permissions", () => {
  it("adds permission inputs and pipeline values to stack modules", async () => {
    const definitions = await Promise.all([
      compileDefinitionFile(join(repoRoot, "compute", "lambda", "rvn-lambda-definition.yml")),
      compileDefinitionFile(join(repoRoot, "compute", "ecs_service", "rvn-ecs-web-definition.yml")),
      compileDefinitionFile(join(repoRoot, "stack", "terraform", "rvn-stack-definition.yml")),
    ]);

    const applyPermissions =
      '<< module.input.terraform_apply_default_policies_enabled == false ? {"replace": module.input.terraform_apply_iam_policy_arns} : (module.input.terraform_apply_iam_policy_arns ? {"attach": module.input.terraform_apply_iam_policy_arns} : nil) >>';
    const planPermissions =
      '<< module.input.terraform_plan_default_policies_enabled == false ? {"replace": module.input.terraform_plan_iam_policy_arns} : (module.input.terraform_plan_iam_policy_arns ? {"attach": module.input.terraform_plan_iam_policy_arns} : nil) >>';

    for (const definition of definitions) {
      const inputs = getModuleInputs(definition.module);
      findInput(inputs, "terraform_plan_default_policies_enabled");
      findInput(inputs, "terraform_plan_iam_policy_arns");
      findInput(inputs, "terraform_apply_default_policies_enabled");
      findInput(inputs, "terraform_apply_iam_policy_arns");

      const stack = assertRecord(definition.module.stack, `${definition.type}.module.stack`);
      const pipelines = assertRecord(stack.pipelines, `${definition.type}.module.stack.pipelines`);
      const defaults = assertRecord(pipelines.defaults, `${definition.type}.module.stack.pipelines.defaults`);
      const pipelineInputs = assertRecord(defaults.input, `${definition.type}.module.stack.pipelines.defaults.input`);
      assert.equal(pipelineInputs.plan_permissions, planPermissions);
      assert.equal(pipelineInputs.apply_permissions, applyPermissions);
    }
  });
});

function getModuleInputs(module: Record<string, unknown>): Record<string, unknown>[] {
  const inputs = module.inputs;
  assert.ok(Array.isArray(inputs), "module.inputs should be an array");
  return inputs.map((input) => {
    assert.ok(isRecord(input), "module input should be an object");
    return input;
  });
}

function getModuleBuild(module: Record<string, unknown>): Record<string, unknown> {
  assert.ok(isRecord(module.build), "module.build should be an object");
  return module.build;
}

function getDeployInputs(module: Record<string, unknown>): Record<string, unknown>[] {
  const deploy = assertRecord(module.deploy, "module.deploy");
  const inputs = deploy.inputs;
  assert.ok(Array.isArray(inputs), "module.deploy.inputs should be an array");
  return inputs.map((input) => assertRecord(input, "deploy input"));
}

function findInput(inputs: Record<string, unknown>[], id: string): Record<string, unknown> {
  const input = inputs.find((candidate) => candidate.id === id);
  assert.ok(input, `expected input ${id}`);
  return input;
}

function getValueOptions(input: Record<string, unknown>): unknown[] {
  const values = input.values;
  assert.ok(Array.isArray(values), `${String(input.id)} should have values`);
  return values.map((value) => {
    assert.ok(isRecord(value), "value option should be an object");
    return value.value;
  });
}

function getBuildSourceShowWhen(input: Record<string, unknown>): unknown {
  const showWhen = assertRecord(input.show_when, `${String(input.id)}.show_when`);
  return showWhen.build_source;
}

type CompiledJob = {
  id: unknown;
  name: unknown;
  enabled: unknown;
  schedule: unknown;
  timeout: unknown;
  retry: unknown;
  concurrency: unknown;
  target: unknown;
};

/**
 * Evaluates the `jobs` expression, which is expr-lang (`map(list, {... #.field ...})`), by
 * translating the few constructs it uses into JavaScript: `map` over the list, `#` for the item,
 * `nil` for null and `int` for truncation.
 */
function compileJobsExpression(
  expression: string,
): (input: Record<string, unknown>, stack: Record<string, unknown>) => CompiledJob[] {
  assert.ok(expression.startsWith("<< ") && expression.endsWith(" >>"));
  const match = /^map\((.+?), (\{.*\})\)$/s.exec(expression.slice(3, -3).trim());
  assert.ok(match, "jobs is a single map() over the configured jobs");
  const [, list, body] = match;
  const js = `return (${list}).map((job) => (${body.replace(/#\./g, "job.")}));`;
  return (input, stack) =>
    new Function("module", "stack", "nil", "int", js)({ input }, stack, null, Math.trunc);
}

function getTerraformVariable(module: Record<string, unknown>, key: string): unknown {
  const stack = assertRecord(module.stack, "module.stack");
  const pipelines = assertRecord(stack.pipelines, "module.stack.pipelines");
  const defaults = assertRecord(pipelines.defaults, "module.stack.pipelines.defaults");
  const input = assertRecord(defaults.input, "module.stack.pipelines.defaults.input");
  const terraformVariables = assertRecord(input.terraform_variables, "module.stack.pipelines.defaults.input.terraform_variables");
  return terraformVariables[key];
}

function getTerraformVariableAt(module: Record<string, unknown>, key: string, ...path: string[]): unknown {
  let value = getTerraformVariable(module, key);
  for (const segment of path) {
    value = assertRecord(value, `terraform_variables.${key}`)[segment];
  }
  return value;
}

function assertString(value: unknown): string {
  if (typeof value !== "string") {
    assert.fail("expected string");
  }
  return value;
}

function assertRecord(value: unknown, name: string): Record<string, unknown> {
  assert.ok(isRecord(value), `${name} should be an object`);
  return value;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
