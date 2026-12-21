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

  global_secondary_indexes = [
    { name = "by_customer", hash_key = "customer_id", range_key = "created_at", projection_type = "ALL" },
  ]
}

run "on_demand_table_with_index" {
  command = apply

  assert {
    condition     = toset([for a in aws_dynamodb_table.this.attribute : a.name]) == toset(["order_id", "created_at", "shipped_at"])
    error_message = "The table should declare only its own keys and local secondary index keys."
  }

  assert {
    condition     = keys(aws_dynamodb_global_secondary_index.this) == ["by_customer"]
    error_message = "Each global secondary index should be its own resource, keyed by index name."
  }

  assert {
    condition = [for k in aws_dynamodb_global_secondary_index.this["by_customer"].key_schema : "${k.key_type}:${k.attribute_name}:${k.attribute_type}"] == [
      "HASH:customer_id:S",
      "RANGE:created_at:N",
    ]
    error_message = "The index key schema should list the hash key, then the range key, with types from var.attributes."
  }

  assert {
    condition     = length(aws_dynamodb_global_secondary_index.this["by_customer"].provisioned_throughput) == 0
    error_message = "An index on an on-demand table must not set provisioned capacity."
  }

  assert {
    condition     = output.global_secondary_index_names == ["by_customer"] && keys(output.global_secondary_index_arns) == ["by_customer"]
    error_message = "Index outputs should list the configured index."
  }
}

# The table exists from the run above. An index added now must be planned.
run "index_added_after_creation" {
  command = plan

  variables {
    global_secondary_indexes = [
      { name = "by_customer", hash_key = "customer_id", range_key = "created_at", projection_type = "ALL" },
      { name = "by_status", hash_key = "status", range_key = "total", projection_type = "INCLUDE", non_key_attributes = ["customer_id"] },
    ]
  }

  assert {
    condition     = keys(aws_dynamodb_global_secondary_index.this) == ["by_customer", "by_status"]
    error_message = "An index added after the table exists should be planned as a new resource."
  }

  assert {
    condition     = aws_dynamodb_global_secondary_index.this["by_status"].projection[0].non_key_attributes == toset(["customer_id"])
    error_message = "An INCLUDE projection should carry its non-key attributes."
  }

  assert {
    condition     = toset([for a in aws_dynamodb_table.this.attribute : a.name]) == toset(["order_id", "created_at", "shipped_at"])
    error_message = "Adding an index should not change the attributes the table declares."
  }
}

run "index_removed_after_creation" {
  command = plan

  variables {
    global_secondary_indexes = []
  }

  assert {
    condition     = length(aws_dynamodb_global_secondary_index.this) == 0 && output.global_secondary_index_names == []
    error_message = "Removing an index from the list should plan its removal."
  }
}

run "index_key_must_be_a_defined_attribute" {
  command = plan

  variables {
    name = "orders-missing-attribute"
    global_secondary_indexes = [
      { name = "by_region", hash_key = "region", projection_type = "ALL" },
    ]
  }

  expect_failures = [
    aws_dynamodb_global_secondary_index.this,
  ]
}

run "attribute_must_have_one_type" {
  command = plan

  variables {
    name = "orders-conflicting-attribute"
    attributes = [
      { name = "order_id", type = "S" },
      { name = "created_at", type = "N" },
      { name = "shipped_at", type = "N" },
      { name = "customer_id", type = "S" },
      { name = "customer_id", type = "N" },
    ]
  }

  expect_failures = [
    var.attributes,
  ]
}

run "index_names_must_be_unique" {
  command = plan

  variables {
    name = "orders-duplicate-index"
    global_secondary_indexes = [
      { name = "by_customer", hash_key = "customer_id", projection_type = "ALL" },
      { name = "by_customer", hash_key = "status", projection_type = "ALL" },
    ]
  }

  expect_failures = [
    var.global_secondary_indexes,
  ]
}

run "autoscaled_index_must_exist" {
  command = plan

  variables {
    name           = "orders-unknown-index"
    billing_mode   = "PROVISIONED"
    read_capacity  = 5
    write_capacity = 5

    autoscaling_enabled = true
    autoscaling_indexes = {
      by_region = { read = { min_capacity = 1, max_capacity = 10 } }
    }
  }

  expect_failures = [
    aws_appautoscaling_target.gsi,
  ]
}
