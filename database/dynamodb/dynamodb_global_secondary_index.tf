################################################################################
# DynamoDB Global Secondary Indexes
################################################################################

# Each index is its own resource so that indexes can be added, changed, and
# removed after the table exists. Do not also declare global_secondary_index
# blocks on aws_dynamodb_table.this: the provider does not support mixing them.
resource "aws_dynamodb_global_secondary_index" "this" {
  for_each = local.global_secondary_indexes

  table_name = aws_dynamodb_table.this.name
  index_name = each.key

  key_schema {
    attribute_name = each.value.hash_key
    attribute_type = lookup(local.attribute_types, each.value.hash_key, null)
    key_type       = "HASH"
  }

  dynamic "key_schema" {
    for_each = each.value.range_key != null ? [each.value.range_key] : []
    content {
      attribute_name = key_schema.value
      attribute_type = lookup(local.attribute_types, key_schema.value, null)
      key_type       = "RANGE"
    }
  }

  projection {
    projection_type    = each.value.projection_type
    non_key_attributes = each.value.projection_type == "INCLUDE" ? each.value.non_key_attributes : null
  }

  # An index on a provisioned table needs its own capacity. An index that sets
  # none starts with the table's capacity.
  dynamic "provisioned_throughput" {
    for_each = local.is_provisioned ? [1] : []
    content {
      read_capacity_units  = try(coalesce(each.value.read_capacity, var.read_capacity), null)
      write_capacity_units = try(coalesce(each.value.write_capacity, var.write_capacity), null)
    }
  }

  dynamic "timeouts" {
    for_each = (var.timeouts.create != null || var.timeouts.update != null || var.timeouts.delete != null) ? [1] : []
    content {
      create = var.timeouts.create
      update = var.timeouts.update
      delete = var.timeouts.delete
    }
  }

  lifecycle {
    precondition {
      condition = alltrue([
        for key in compact([each.value.hash_key, each.value.range_key]) : contains(keys(local.attribute_types), key)
      ])
      error_message = "Every hash_key and range_key of global secondary index \"${each.key}\" must be defined in var.attributes."
    }

    # When autoscaling manages capacity, Terraform should not revert an index to its configured capacity on subsequent plans.
    ignore_changes = [
      provisioned_throughput,
    ]
  }
}
