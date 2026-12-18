# GetCallerIdentity needs real credentials, so the plan doesn't read it.
data "aws_caller_identity" "current" {
  count = 0
}

output "aws_account_id" {
  value = "123456789012"
}
