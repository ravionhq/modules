mock_provider "aws" {
  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_region.current
    values = {
      region = "us-east-1"
    }
  }
}

variables {
  name      = "orders"
  hash_key  = "order_id"
  range_key = "created_at"

  attributes = [
    { name = "order_id", type = "S" },
    { name = "created_at", type = "N" },
    { name = "shipped_at", type = "N" },
    { name = "customer_id", type = "S" },
    { name = "status", type = "S" },
    { name = "total", type = "N" },
  ]

  local_secondary_indexes = [
    { name = "by_shipped_at", range_key = "shipped_at", projection_type = "KEYS_ONLY" },
  ]

  billing_mode   = "PROVISIONED"
  read_capacity  = 5
  write_capacity = 6

  global_secondary_indexes = [
    { name = "by_customer", hash_key = "customer_id", projection_type = "ALL" },
    { name = "by_status", hash_key = "status", projection_type = "KEYS_ONLY", read_capacity = 2, write_capacity = 3 },
  ]

  autoscaling_enabled = true
  autoscaling_indexes = {
    by_status = {
      read  = { min_capacity = 2, max_capacity = 20 }
      write = { min_capacity = 3, max_capacity = 30 }
    }
  }
}

run "provisioned_table_with_autoscaled_index" {
  command = apply

  assert {
    condition = (
      aws_dynamodb_global_secondary_index.this["by_customer"].provisioned_throughput[0].read_capacity_units == 5 &&
      aws_dynamodb_global_secondary_index.this["by_customer"].provisioned_throughput[0].write_capacity_units == 6
    )
    error_message = "An index that sets no capacity should start with the table's capacity."
  }

  assert {
    condition = (
      aws_dynamodb_global_secondary_index.this["by_status"].provisioned_throughput[0].read_capacity_units == 2 &&
      aws_dynamodb_global_secondary_index.this["by_status"].provisioned_throughput[0].write_capacity_units == 3
    )
    error_message = "An index that sets its own capacity should use it."
  }

  assert {
    condition = { for k, v in aws_appautoscaling_target.gsi : k => v.resource_id } == {
      "by_status/read"  = "table/orders/index/by_status"
      "by_status/write" = "table/orders/index/by_status"
    }
    error_message = "Index autoscaling targets should point at the index resources."
  }
}

# Autoscaling changes index capacity outside Terraform, so a later plan must
# keep the capacity in state instead of resetting it to the configured value.
run "index_capacity_is_left_to_autoscaling" {
  command = plan

  variables {
    global_secondary_indexes = [
      { name = "by_customer", hash_key = "customer_id", projection_type = "ALL" },
      { name = "by_status", hash_key = "status", projection_type = "KEYS_ONLY", read_capacity = 50, write_capacity = 60 },
    ]
  }

  assert {
    condition = (
      aws_dynamodb_global_secondary_index.this["by_status"].provisioned_throughput[0].read_capacity_units == 2 &&
      aws_dynamodb_global_secondary_index.this["by_status"].provisioned_throughput[0].write_capacity_units == 3
    )
    error_message = "A capacity change on an existing index should not be planned."
  }
}
