# The tailnet policy file. Tailscale validates the policy and runs its "tests"
# before accepting it, so a policy that fails a test fails the apply and leaves
# the live policy unchanged.
resource "tailscale_acl" "this" {
  acl                  = var.policy
  reset_acl_on_destroy = var.reset_acl_on_destroy
}

# A tailnet always has a policy file. Adopt the live one on the first run so the
# plan shows the difference instead of failing on content it did not create.
# Once the policy is in state this block does nothing.
import {
  to = tailscale_acl.this
  id = "acl"
}
