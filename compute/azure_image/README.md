# Azure image

Creates what Azure Compute Gallery images are built with. Image versions are
released only through deploys of the `rvn-azure-image` module definition: each
deploy builds an image on a builder VM from a parent image and ordered
components, captures it as a new version of the module's image definition,
tests it on a VM booted from it, publishes it when asked, and retires older
versions.

This is the Azure counterpart of `compute/gce_image`. Like it, a build is a VM
the deploy drives itself rather than a managed builder (Azure VM Image Builder),
so that the same component scripts run in the same three phases, test steps
included, on a VM booted from the finished image.

## What Terraform creates

- A resource group, `<name>-image` unless `resource_group_name` is set. The
  deploys' builder and test VMs and image versions live in it too.
- An Azure Compute Gallery and one image definition for generalized Linux
  images, with the generation, architecture and features you choose.
- A builder user-assigned managed identity. Every builder and test VM runs as
  it. It can read its own components, plus the roles and containers you grant
  it.
- A private storage account with a `components` container holding one bash
  script per component, each named by a hash of its content. Blob versioning is
  on, and a lifecycle rule deletes earlier versions after
  `component_retention_days`.
- Role assignments: Storage Blob Data Reader for the builder identity on the
  component container, and the optional grants below.

It creates no VM and no image version. Applying the module never builds an
image.

## What each deploy does

Each deploy is one release:

1. Creates a builder VM from the parent image in `subnet_id` with the builder
   identity attached, runs every component's build steps and then every
   component's validate steps through Run Command, deprovisions the Azure
   Linux agent, and deallocates and generalizes the VM.
2. Captures the VM as a new version of the image definition
   (`az sig image-version create --virtual-machine`), excluded from latest and
   replicated to the replica regions, and deletes the builder.
3. Creates a test VM from the version and runs every component's test steps. A
   failure deletes the version and fails the deploy. The test VM is deleted
   either way.
4. When `publish` is on, includes the version in latest
   (`exclude_from_latest = false`), so a VM created from the image definition
   ID boots it.
5. Retires older versions past the retention counts.

A redeploy or a rollback releases an earlier deploy's version again without
rebuilding it. Builder and test VMs, with their disks and network interfaces,
are deleted when a deploy ends, whether it succeeded, failed, or was cancelled.

## Components

A component is a list of named steps in three phases:

| Phase | Runs on | Use it for |
| --- | --- | --- |
| `build_steps` | the builder VM | Installing and configuring what the image carries |
| `validate_steps` | the builder VM, after every component's build steps | Checking the build before the image is captured |
| `test_steps` | a VM booted from the finished image version | Checking what the image carries and nothing else |

A step runs its `commands` in order as one bash script with
`set -euo pipefail` and stdin closed, so the phase stops at the first command
that exits non-zero. `timeout_seconds`, in whole seconds, stops a step that runs
too long.

The module writes each component into one blob,
`https://<component_storage_account>.blob.core.windows.net/components/components/<name>-<hash>.sh`,
that runs one phase:

```bash
bash app-0123456789abcdef.sh build    # or validate, or test
```

Every step is embedded base64-encoded, so no command can break the script's
quoting. The script prints `azure-image: <phase> step <name> started` before
each step and `azure-image: <phase> step <name> failed with exit <code>` when
one fails, then exits with that code. Copy a script to a VM of your own and run
it to debug a component.

A changed component is a new blob beside the old one, and the next deploy
builds with it. The apply deletes the old blob, but blob versioning keeps it
readable by version ID until the lifecycle rule removes it. Azure counts
`component_retention_days` from when a script was first uploaded, not from when
an apply removed it, so a script older than that can disappear on the next
daily lifecycle run after it is replaced; a build already running with it then
fails, and the next deploy succeeds.

The builder and test VMs run the scripts through Run Command, which downloads
them as the builder identity. Build on a parent image that ships the Azure
Linux agent, as every Marketplace Linux image does, and keep it in the image if
its test steps should run.

## Parameters

Put the values that change between releases, such as a release version, in
`parameter_definitions`. A step reads one as an environment variable of the same
name, so parameter names are shell variable names:

```hcl
parameter_definitions = [
  { name = "ReleaseVersion", value = "v1.2.3" },
  { name = "Channel", default = "stable" },
]
build_steps = [
  { name = "Install", commands = ["curl -fsSLo /usr/local/bin/app https://releases.example.com/$ReleaseVersion/app"] },
]
```

A parameter's `value` is passed by each deploy, and a deploy's
`component_parameters` override it. A parameter neither sets takes its
`default`; one with neither stays unset, and a step that reads it fails.
`component_refs` carries each component's values to the deploy, so a new release
never needs an apply.

## Image definition and sharing

Every version belongs to one image definition. Its generation
(`hyper_v_generation`), `architecture`, `trusted_launch_supported`,
`accelerated_network_support_enabled` and `disk_controller_type_nvme_enabled`
must match the parent image and the builder's VM size. Changing any of them, or
`image_identifier`, replaces the image definition, which Azure refuses while it
holds versions.

The gallery is private. `image_reader_principal_ids` get Reader on the image
definition, which is all an identity in another subscription or tenant needs to
create VMs from its versions. A VM can boot a version only in the regions it is
replicated to; the deploy replicates to the module definition's replica regions.

## Retention

Each deploy keeps the newest `retention_published_image_count` versions (5 by
default) in latest, and the next `retention_private_image_count` (10 by
default) out of it. Older published versions are excluded from latest and get
an end-of-life date. Versions past both counts are deleted. Both are inputs of
the module definition rather than Terraform variables, because only the deploy
reads them.

Destroying the module never deletes image versions, which VMs and other
subscriptions may still use. Azure refuses to delete the gallery, and the
resource group, while it holds versions or VMs: delete the versions first, then
destroy.

## Usage

```hcl
module "image" {
  source = "git::https://github.com/ravionhq/modules.git//compute/azure_image?ref=v1.0.0"

  name                  = "app-image"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"
  subnet_id             = module.network.private_subnet_id

  components = [
    {
      name = "provision"

      parameter_definitions = [
        { name = "ReleaseVersion", value = "v1.2.3" },
      ]

      build_steps = [
        {
          name = "InstallRelease"
          commands = [
            "curl -fsSL https://aka.ms/InstallAzureCLIDeb | bash",
            "az login --identity",
            "az storage blob download --auth-mode login --account-name acmereleases -c releases -n $ReleaseVersion/app -f /usr/local/bin/app",
            "chmod 0755 /usr/local/bin/app",
          ]
        },
      ]

      test_steps = [
        { name = "AppRuns", commands = ["/usr/local/bin/app --version"], timeout_seconds = 60 },
      ]
    },
  ]

  builder_storage_container_ids = [
    "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/releases/providers/Microsoft.Storage/storageAccounts/acmereleases/blobServices/default/containers/releases",
  ]
}
```

A deploy reads `azure_subscription_id`, `location`, `resource_group_name`,
`builder_identity_id`, `builder_identity_client_id`, `component_refs`,
`subnet_id`, `gallery_name`, `image_definition_name`, `image_definition_id`,
`image_definition` and `tags` from the outputs. The parent image, VM size, OS
disk, zone, public IP, replica regions and storage, and retention are module
definition inputs the deploy reads directly.

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.10.0 |
| azurerm | >= 4.65, < 5.0 |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Prefix of the resource group, builder identity, component storage account, gallery, image definition, and every builder and test VM. 1-40 characters | `string` | n/a | yes |
| azure_subscription_id | Subscription images are built and stored in | `string` | n/a | yes |
| location | Region of the gallery, the component storage, and the build VMs | `string` | n/a | yes |
| resource_group_name | Resource group the module creates | `string` | `"<name>-image"` | no |
| subnet_id | Subnet the builder and test VMs join, in `azure_subscription_id` | `string` | n/a | yes |
| components | Components each build runs, in order: `name`, optional `description`, `parameter_definitions` (`name`, `value`, `default`, `description`), and `build_steps`/`validate_steps`/`test_steps` (`name`, `commands`, `timeout_seconds`) | `list(object)` | n/a | yes |
| component_retention_days | Days an earlier component script version stays readable, counted from its upload | `number` | `30` | no |
| image_description | Description of the image definition | `string` | `null` | no |
| image_identifier | Publisher, offer and SKU of the image definition | `object` | `ravion` / name / `linux` | no |
| hyper_v_generation | `V1` or `V2` | `string` | `"V2"` | no |
| architecture | `x64` or `Arm64` | `string` | `"x64"` | no |
| trusted_launch_supported | Let VMs boot the images with or without Trusted Launch | `bool` | `true` | no |
| accelerated_network_support_enabled | Mark the images as supporting accelerated networking | `bool` | `true` | no |
| disk_controller_type_nvme_enabled | Mark the images as supporting the NVMe disk controller | `bool` | `false` | no |
| image_reader_principal_ids | Object IDs granted Reader on the image definition | `list(string)` | `[]` | no |
| builder_role_assignments | Roles for the builder identity, as `{role_definition_name, scope}` | `list(object)` | `[]` | no |
| builder_storage_container_ids | Blob containers the builder identity may read | `list(string)` | `[]` | no |
| deployer_principal_ids | Object IDs granted Managed Identity Operator on the builder identity | `list(string)` | `[]` | no |
| tags | Tags for every resource and image version | `map(string)` | `{}` | no |
| module_instance_id | Id of the Ravion module instance. Ravion sets it | `string` | `null` | no |

## Outputs

| Name | Description |
|------|-------------|
| name | Name prefix of the builder and test VMs |
| azure_subscription_id | Subscription images are built and stored in |
| location | Region of the gallery and the build VMs |
| resource_group_name | Resource group of the gallery and the build VMs |
| tags | Tags every image version carries |
| builder_identity_id | Identity the builder and test VMs run as |
| builder_identity_client_id | Client ID Run Command downloads the scripts with |
| builder_identity_principal_id | Object ID of the builder identity |
| component_storage_account | Storage account holding the component scripts |
| component_container | Blob container holding the component scripts |
| component_refs | Every component in run order, as `{name, url, sha256, parameters}` |
| gallery_name | Azure Compute Gallery of the image versions |
| gallery_id | Resource ID of the gallery |
| image_definition_name | Image definition each deploy adds a version to |
| image_definition_id | Resource ID of the image definition; boots its newest published version |
| image_definition | `{hyper_v_generation, architecture, trusted_launch_supported}` a builder must match |
| subnet_id | Subnet the builder and test VMs join |
| virtual_network_name | Virtual network of that subnet |
| module_instance_id | Id of the Ravion module instance these resources belong to |

## Testing

```bash
tofu init -backend=false
tofu test
python3 -B -m unittest discover -s tests -p 'test_*.py' -v
```

The Python tests render real component scripts and run them with bash.
