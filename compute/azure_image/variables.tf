################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name prefix of the resource group, the builder identity, the component storage account, the gallery and image definition, and the builder and test VMs each deploy creates."

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,38}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-40 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number, so that VM names stay within Azure's 64 character limit."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription images are built and stored in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the gallery, the component storage account, and the builder and test VMs, such as eastus. Deploys can replicate image versions to other regions."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name in lowercase without spaces, such as eastus or westeurope."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group the module creates for its resources and the deploys' VMs and image versions. Defaults to <name>-image."
  default     = null

  validation {
    condition     = var.resource_group_name == null || can(regex("^[-\\w\\._\\(\\)]{1,89}[-\\w_\\(\\)]$", var.resource_group_name))
    error_message = "The resource_group_name must be 1-90 letters, numbers, underscores, hyphens, periods, and parentheses, and must not end with a period."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags to assign to all resources, and to every image version a deploy creates."
  default     = {}
}

variable "module_instance_id" {
  type        = string
  description = "Id of the Ravion module instance these resources belong to. Ravion sets it; null outside Ravion."
  default     = null
}

################################################################################
# Components
################################################################################

variable "components" {
  type = list(object({
    name        = string
    description = optional(string)
    parameter_definitions = optional(list(object({
      name        = string
      default     = optional(string)
      description = optional(string)
      value       = optional(string)
    })), [])
    build_steps = optional(list(object({
      name            = string
      commands        = list(string)
      timeout_seconds = optional(number)
    })), [])
    validate_steps = optional(list(object({
      name            = string
      commands        = list(string)
      timeout_seconds = optional(number)
    })), [])
    test_steps = optional(list(object({
      name            = string
      commands        = list(string)
      timeout_seconds = optional(number)
    })), [])
  }))
  description = "Components each build runs, in order. Each becomes one bash script in the component storage container: its build and validate steps run on the builder VM, its test steps on a VM booted from the finished image. Steps run their commands in order and stop at the first one that exits non-zero. Parameters reach the steps as environment variables of the same name; a deploy passes each parameter's value, or its own override, and a parameter neither sets falls back to its default."

  validation {
    condition     = length(var.components) > 0
    error_message = "The components must name at least one component."
  }

  validation {
    condition     = length(distinct([for c in var.components : c.name])) == length(var.components)
    error_message = "Each component must have a unique name."
  }

  validation {
    condition     = alltrue([for c in var.components : can(regex("^[a-z0-9]([a-z0-9_-]{0,38}[a-z0-9])?$", c.name))])
    error_message = "Each component name must be 1-40 lowercase letters, numbers, hyphens, or underscores, starting and ending with a letter or number."
  }

  validation {
    condition     = alltrue([for c in var.components : length(c.build_steps) + length(c.validate_steps) + length(c.test_steps) > 0])
    error_message = "Each component must have at least one step."
  }

  validation {
    condition = alltrue(flatten([
      for c in var.components : [
        for step in concat(c.build_steps, c.validate_steps, c.test_steps) :
        can(regex("^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$", step.name)) && length(step.commands) > 0 && (step.timeout_seconds == null ? true : step.timeout_seconds >= 1 && floor(step.timeout_seconds) == step.timeout_seconds)
      ]
    ]))
    error_message = "Each step needs a name of 1-128 letters, numbers, hyphens, or underscores starting with a letter or number, at least one command, and a timeout_seconds of whole seconds, at least 1, when one is set."
  }

  validation {
    condition = alltrue([
      for c in var.components : alltrue([for phase in [c.build_steps, c.validate_steps, c.test_steps] : length(distinct([for step in phase : step.name])) == length(phase)])
    ])
    error_message = "Step names must be unique within each phase of a component."
  }

  validation {
    condition = alltrue(flatten([
      for c in var.components : [for p in c.parameter_definitions : can(regex("^[A-Za-z_][A-Za-z0-9_]{0,127}$", p.name))]
    ]))
    error_message = "Each parameter name must be a shell variable name: 1-128 letters, numbers, or underscores, not starting with a number."
  }

  validation {
    condition = alltrue([
      for c in var.components : length(distinct([for p in c.parameter_definitions : p.name])) == length(c.parameter_definitions)
    ])
    error_message = "Parameter names must be unique within each component."
  }
}

variable "component_retention_days" {
  type        = number
  description = "Days a component script's earlier versions stay readable by version ID, so a build that started before an apply can still download the script it was given. Azure counts the days from when the script was first uploaded, not from when an apply removed it."
  default     = 30

  validation {
    condition     = var.component_retention_days >= 1 && var.component_retention_days == floor(var.component_retention_days)
    error_message = "The component_retention_days must be a whole number of at least 1."
  }
}

################################################################################
# Image definition
################################################################################

variable "image_description" {
  type        = string
  description = "Description of the image definition every image version belongs to."
  default     = null

  validation {
    condition     = var.image_description == null || length(coalesce(var.image_description, " ")) <= 1024
    error_message = "The image_description must be 1024 characters or fewer."
  }
}

variable "image_identifier" {
  type = object({
    publisher = string
    offer     = string
    sku       = string
  })
  description = "Publisher, offer and SKU of the image definition. Null uses ravion, the name, and linux. Changing it replaces the image definition."
  default     = null

  validation {
    condition = var.image_identifier == null || alltrue([
      for v in [try(var.image_identifier.publisher, ""), try(var.image_identifier.offer, ""), try(var.image_identifier.sku, "")] :
      can(regex("^[A-Za-z0-9]([A-Za-z0-9._-]{0,126}[A-Za-z0-9])?$", v))
    ])
    error_message = "Each of publisher, offer and sku must be 1-128 letters, numbers, periods, hyphens, or underscores, starting and ending with a letter or number."
  }
}

variable "hyper_v_generation" {
  type        = string
  description = "VM generation of every image version. The parent image must be of the same generation. Changing it replaces the image definition."
  default     = "V2"

  validation {
    condition     = contains(["V1", "V2"], var.hyper_v_generation)
    error_message = "The hyper_v_generation must be V1 or V2."
  }
}

variable "architecture" {
  type        = string
  description = "CPU architecture of every image version. The parent image and the VM size must match it. Changing it replaces the image definition."
  default     = "x64"

  validation {
    condition     = contains(["x64", "Arm64"], var.architecture)
    error_message = "The architecture must be x64 or Arm64."
  }
}

variable "trusted_launch_supported" {
  type        = bool
  description = "Let VMs boot the images with or without Trusted Launch. Needs hyper_v_generation V2. Changing it replaces the image definition."
  default     = true
}

variable "accelerated_network_support_enabled" {
  type        = bool
  description = "Mark the images as supporting accelerated networking. Changing it replaces the image definition."
  default     = true
}

variable "disk_controller_type_nvme_enabled" {
  type        = bool
  description = "Mark the images as supporting the NVMe disk controller, as well as SCSI. Changing it replaces the image definition."
  default     = false
}

variable "image_reader_principal_ids" {
  type        = list(string)
  description = "Object IDs of identities granted Reader on the image definition, so they can create VMs from its image versions."
  default     = []

  validation {
    condition     = alltrue([for id in var.image_reader_principal_ids : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", id))])
    error_message = "Each image reader must be a principal object ID (a GUID)."
  }
}

################################################################################
# Builder
################################################################################

variable "subnet_id" {
  type        = string
  description = "Resource ID of the subnet the builder and test VMs join, such as the private subnet of an Azure Virtual Network module. It must be in azure_subscription_id."

  validation {
    condition     = can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.subnet_id))
    error_message = "The subnet_id must be a subnet resource ID, such as /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>."
  }
}

variable "builder_role_assignments" {
  type = list(object({
    role_definition_name = string
    scope                = string
  }))
  description = "Roles granted to the builder identity, beyond reading its component scripts, each at its own scope, such as AcrPull on a container registry."
  default     = []

  validation {
    condition = alltrue([
      for a in var.builder_role_assignments :
      length(trimspace(a.role_definition_name)) > 0 && can(regex("(?i)^/(subscriptions/[^/]+|providers/Microsoft\\.Management/managementGroups/[^/]+)(/.*)?$", a.scope))
    ])
    error_message = "Each builder role assignment needs a role name and a scope that is a resource ID, a subscription, or a management group."
  }

  validation {
    condition     = length(distinct([for a in var.builder_role_assignments : "${a.role_definition_name}|${a.scope}"])) == length(var.builder_role_assignments)
    error_message = "Each builder role assignment must be unique."
  }
}

variable "builder_storage_container_ids" {
  type        = list(string)
  description = "Resource IDs of blob containers the builder identity may read, granted Storage Blob Data Reader on each."
  default     = []

  validation {
    condition     = alltrue([for id in var.builder_storage_container_ids : can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Storage/storageAccounts/[a-z0-9]{3,24}/blobServices/default/containers/[a-z0-9-]{3,63}$", id))])
    error_message = "Each builder storage container must be a container resource ID, such as /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Storage/storageAccounts/<account>/blobServices/default/containers/<container>."
  }
}

variable "deployer_principal_ids" {
  type        = list(string)
  description = "Object IDs of other identities that start builds and so must attach the builder identity to VMs. Each is granted Managed Identity Operator on that identity only."
  default     = []

  validation {
    condition     = alltrue([for id in var.deployer_principal_ids : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", id))])
    error_message = "Each deployer must be a principal object ID (a GUID)."
  }
}
