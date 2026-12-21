locals {
  region = coalesce(var.region, data.aws_region.current.region)
}

################################################################################
# Local Values
################################################################################

locals {
  # Tags
  default_tags = {
    ManagedBy = "terraform"
    Module    = "database/dynamodb"
  }
  tags = merge(local.default_tags, var.tags)

  # Billing mode flags
  is_provisioned = var.billing_mode == "PROVISIONED"

  # Attribute types by name, for every attribute passed to the module
  attribute_types = { for a in var.attributes : a.name => a.type }

  # Attributes the table resource declares: its own keys and local secondary index keys.
  # Global secondary index keys are declared on the index resources instead, because
  # the table resource rejects attributes that none of its own keys use.
  table_attribute_names = distinct(compact(concat(
    [var.hash_key, var.range_key],
    [for lsi in var.local_secondary_indexes : lsi.range_key],
  )))
  table_attributes = [for a in var.attributes : a if contains(local.table_attribute_names, a.name)]

  # Global secondary indexes keyed by name, one resource each
  global_secondary_indexes = { for gsi in var.global_secondary_indexes : gsi.name => gsi }

  # Autoscaling is only valid for provisioned tables
  create_table_autoscaling = var.autoscaling_enabled && local.is_provisioned

  # Per-GSI autoscaling targets expressed as a flat map keyed by "<gsi>/<read|write>"
  gsi_autoscaling_targets = local.create_table_autoscaling ? merge(
    {
      for k, v in var.autoscaling_indexes : "${k}/read" => merge(v.read, { index_name = k })
      if v.read != null
    },
    {
      for k, v in var.autoscaling_indexes : "${k}/write" => merge(v.write, { index_name = k })
      if v.write != null
    },
  ) : {}

  # Global table replication uses the top-level replica block on aws_dynamodb_table.
  # Streams are required for v2 replicas; validated in the table resource.
  has_replicas = length(var.replicas) > 0
}
