# Ravion AWS account module. See README.md.
#
# The IAM roles, policies and OIDC provider are in iam.gen.tf.json, which
# Ravion generates from the same source as its CloudFormation template, so
# both grant exactly the same permissions. Do not edit that file.
#
# This file reports the setup to Ravion, which is what CloudFormation's
# authenticator does for the template: Ravion records the roles and their
# version, then checks it can assume each role before using it.

data "aws_caller_identity" "current" {
  count = var.send_callback ? 1 : 0
}

locals {
  callback_body = var.send_callback ? jsonencode({
    event                = "apply"
    ravion_id            = var.ravion_id
    aws_account_id       = data.aws_caller_identity.current[0].account_id
    role_arn             = aws_iam_role.role.arn
    deployments_role_arn = try(aws_iam_role.deployments_role[0].arn, "")
    terraform_role_arn   = try(aws_iam_role.terraform_role[0].arn, "")
    sandboxes_role_arn   = try(aws_iam_role.sandboxes_role[0].arn, "")
    role_version         = local.ravion_role_version
  }) : ""
}

resource "terraform_data" "callback" {
  count = var.send_callback ? 1 : 0

  # Key rotation alone never replaces the report. Use -replace to recheck.
  triggers_replace = [
    local.callback_body,
    sha256(jsonencode(local.ravion_policy_documents)),
    var.callback_url,
  ]

  provisioner "local-exec" {
    # Only the shell reads the key. Pass the header on stdin, not in argv,
    # and never print the response (even an error could echo the header).
    command = <<-EOT
      set +x
      case "$RAVION_API_TOKEN" in
        ''|*[[:space:]]*) echo 'Set RAVION_API_TOKEN to a Ravion API key before applying.' >&2; exit 1 ;;
      esac
      status=$(curl --disable --no-location --globoff --noproxy localhost,127.0.0.1 \
        --silent --fail --output /dev/null --write-out '%%{http_code}' \
        --connect-timeout 10 --max-time 20 --retry-max-time 40 --retry 5 --retry-all-errors --retry-delay 5 \
        --header @- --header 'Content-Type: application/json' --data-raw "$RAVION_CALLBACK_BODY" "$RAVION_CALLBACK_URL" <<HEADERS
      Authorization: Bearer $RAVION_API_TOKEN
      HEADERS
      ) && case "$status" in 2??) exit 0 ;; esac
      echo "Ravion AWS callback failed (HTTP $status). Check connectivity and RAVION_API_TOKEN." >&2
      exit 1
    EOT
    environment = {
      RAVION_CALLBACK_URL  = var.callback_url
      RAVION_CALLBACK_BODY = local.callback_body
    }
  }

  depends_on = [
    aws_iam_role_policy.role_ravion_policy,
    aws_iam_role_policy.deployments_role_ravion_policy,
    aws_iam_role_policy.terraform_role_ravion_policy,
    aws_iam_role_policy.sandboxes_role_ravion_policy,
    aws_iam_role_policy_attachment.role_managed_policy_broker,
    aws_iam_role_policy_attachment.role_managed_policy_deploy,
    aws_iam_role_policy_attachment.role_managed_policy_deploy2,
    aws_iam_role_policy_attachment.deployments_role_deployments_policy,
    aws_iam_role_policy_attachment.deployments_role_deployments_policy2,
    aws_iam_role_policy_attachment.terraform_role_terraform_policy,
    aws_iam_role_policy_attachment.sandboxes_role_sandboxes_policy,
    aws_iam_role_policy_attachment.sandboxes_role_sandboxes_policy2,
  ]
}

# Each report gives up within a minute, retries included (--retry-max-time
# bounds the retries, --max-time each attempt), so an unreachable Ravion
# never holds up apply or destroy for long.

# On terraform destroy, tells Ravion the roles are going away before they are
# deleted. A destroy-time provisioner can only read its own resource: store
# the non-secret settings, never the key. Turning send_callback off updates
# input in place, so it sends no disconnect then or at destroy.
resource "terraform_data" "disconnect" {
  input = {
    send = var.send_callback
    url  = var.callback_url
    body = jsonencode({
      event     = "destroy"
      ravion_id = var.ravion_id
    })
  }

  provisioner "local-exec" {
    when       = destroy
    on_failure = continue
    command    = <<-EOT
      set +x
      [ "$RAVION_SEND_CALLBACK" = true ] || exit 0
      case "$RAVION_API_TOKEN" in
        ''|*[[:space:]]*) echo 'Skipping Ravion disconnect: set RAVION_API_TOKEN to report it.' >&2; exit 0 ;;
      esac
      curl --disable --no-location --globoff --noproxy localhost,127.0.0.1 \
        --silent --fail --output /dev/null \
        --connect-timeout 10 --max-time 20 --retry-max-time 40 --retry 3 --retry-delay 5 \
        --header @- --header 'Content-Type: application/json' --data-raw "$RAVION_CALLBACK_BODY" "$RAVION_CALLBACK_URL" <<HEADERS
      Authorization: Bearer $RAVION_API_TOKEN
      HEADERS
    EOT
    environment = {
      # Destroy before the first upgraded apply still reads the 1.0.77 URL from state.
      RAVION_SEND_CALLBACK = tostring(self.input.send && can(regex("^(https://api\\.ravion\\.com|http://(localhost|127\\.0\\.0\\.1)(:[0-9]{1,5})?)/(internal/aws-account|aws-accounts)/terraform-callback$", self.input.url)))
      RAVION_CALLBACK_URL  = replace(self.input.url, "/internal/aws-account/terraform-callback", "/aws-accounts/terraform-callback")
      RAVION_CALLBACK_BODY = self.input.body
    }
  }

  # Destroyed before the roles, so Ravion hears first.
  depends_on = [terraform_data.callback, aws_iam_role.role]
}
