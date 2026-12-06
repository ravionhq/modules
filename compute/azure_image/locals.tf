locals {
  ################################################################################
  # Tags
  ################################################################################

  default_tags = {
    ManagedBy = "terraform"
    Module    = "compute/azure_image"
  }
  tags = merge(local.default_tags, var.tags)

  ################################################################################
  # Names
  ################################################################################

  resource_group_name = coalesce(var.resource_group_name, "${var.name}-image")

  # Gallery names allow letters, numbers, underscores and periods, but no
  # hyphens.
  gallery_name = replace(var.name, "-", "_")

  image_identifier = coalesce(var.image_identifier, {
    publisher = "ravion"
    offer     = var.name
    sku       = "linux"
  })

  # Storage account names are 3-24 lowercase letters and numbers, unique across
  # Azure. The start of the name keeps it readable; a hash of the subscription,
  # resource group and name keeps the same name in two subscriptions apart.
  component_storage_account_name = "${substr(replace(var.name, "-", ""), 0, 12)}${substr(sha1("${var.azure_subscription_id}/${local.resource_group_name}/${var.name}"), 0, 12)}"

  # The builder and test VMs join this subnet. Its ID names its network and
  # resource group, which the lookup in data.tf needs.
  subnet_id_parts = regex("(?i)^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\\.Network/virtualNetworks/([^/]+)/subnets/([^/]+)$", var.subnet_id)

  ################################################################################
  # Components
  ################################################################################

  # Each component is written as one bash script that runs one phase:
  #
  #   <component>.sh build|validate|test
  #
  # Every step is embedded base64-encoded, so no command can break the
  # script's quoting, and runs as its own `bash -euo pipefail` with stdin
  # closed: a command that reads stdin cannot swallow the steps after it. The
  # script prints "azure-image: <phase> step <name> started" before each step
  # and "azure-image: <phase> step <name> failed with exit <code>" when one
  # fails, then exits with that code. A parameter the environment leaves unset
  # takes its default; one with no default stays unset.
  component_phases = {
    for c in var.components : c.name => {
      build    = c.build_steps
      validate = c.validate_steps
      test     = c.test_steps
    }
  }

  component_scripts = {
    for c in var.components : c.name => join("\n", flatten([
      "#!/bin/bash",
      "# Component ${c.name}, written by the azure_image module.",
      try(trimspace(c.description), "") == "" ? [] : ["# ${replace(trimspace(c.description), "\n", " ")}"],
      "# Usage: ${c.name}.sh build|validate|test",
      "set -uo pipefail",
      [
        # A command substitution drops trailing newlines, so the decoded default
        # ends in a sentinel that is removed after.
        for p in c.parameter_definitions : p.default == null ? "export ${p.name}" :
        "if [ -z \"$${${p.name}+set}\" ]; then ${p.name}=\"$(printf '%s' '${base64encode(p.default)}' | base64 -d; printf x)\"; ${p.name}=\"$${${p.name}%x}\"; fi; export ${p.name}"
      ],
      # run_step PHASE NAME TIMEOUT BODY. It keeps its state in positional
      # parameters, never in named variables, so no component parameter is
      # overwritten or shadowed on its way to the step.
      "run_step() {",
      "  set -- \"$1\" \"$2\" \"$3\" \"$4\" \"$(mktemp)\"",
      "  if ! printf '%s' \"$4\" | base64 -d > \"$5\"; then",
      "    echo \"azure-image: $1 step $2 could not write its script\"",
      "    rm -f \"$5\"",
      "    exit 1",
      "  fi",
      "  echo \"azure-image: $1 step $2 started\"",
      "  if [ \"$3\" -gt 0 ]; then",
      "    timeout --kill-after=30 \"$3\" bash -euo pipefail \"$5\" < /dev/null",
      "  else",
      "    bash -euo pipefail \"$5\" < /dev/null",
      "  fi",
      "  set -- \"$@\" \"$?\"",
      "  rm -f \"$5\"",
      "  if [ \"$6\" -ne 0 ]; then",
      "    echo \"azure-image: $1 step $2 failed with exit $6\"",
      "    exit \"$6\"",
      "  fi",
      "}",
      "case \"$${1:-}\" in",
      [
        for phase in ["build", "validate", "test"] : concat(
          ["  ${phase})"],
          length(local.component_phases[c.name][phase]) == 0 ? ["    :"] : [
            for step in local.component_phases[c.name][phase] :
            "    run_step ${phase} '${step.name}' ${step.timeout_seconds == null ? 0 : step.timeout_seconds} '${base64encode(join("\n", step.commands))}'"
          ],
          ["    ;;"],
        )
      ],
      "  *)",
      "    echo \"usage: $0 build|validate|test\" >&2",
      "    exit 2",
      "    ;;",
      "esac",
      "",
    ]))
  }

  # A component's blob is named by a hash of its script: a changed component
  # is a new blob beside the old one, never an overwrite.
  component_blobs = {
    for c in var.components : c.name => {
      sha256 = sha256(local.component_scripts[c.name])
      blob   = "components/${c.name}-${substr(sha256(local.component_scripts[c.name]), 0, 16)}.sh"
    }
  }
}
