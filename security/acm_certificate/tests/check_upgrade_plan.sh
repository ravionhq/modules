#!/usr/bin/env bash
set -euo pipefail

# Plans the module against a 1.1.x state (an RSA aws_acm_certificate.this)
# with the real AWS provider schema, refresh disabled. The upgrade must create
# the P-384 certificate and forget the old one: deleting a certificate that
# another module still uses fails, and Ravion runs that module only after this
# one succeeds. HCL test assertions can't see planned actions such as forget,
# and tofu test can't start a run from an existing state.

module_dir="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cp "$module_dir"/*.tf "$module_dir"/.terraform.lock.hcl "$work"/
cp "$module_dir"/tests/upgrade_fixture/*.tf "$module_dir"/tests/upgrade_fixture/terraform.tfvars "$work"/
cp "$module_dir"/tests/upgrade_fixture/v1_1.tfstate "$work"/terraform.tfstate

tofu -chdir="$work" init -input=false -lockfile=readonly -no-color >/dev/null
tofu -chdir="$work" plan -refresh=false -input=false -no-color -out=plan.out >/dev/null
actions=$(tofu -chdir="$work" show -json plan.out |
  jq -c '[.resource_changes[] | select(.type == "aws_acm_certificate") | {address, actions: .change.actions}] | sort_by(.address)')

expected='[{"address":"aws_acm_certificate.p384","actions":["create"]},{"address":"aws_acm_certificate.this","actions":["forget"]}]'
if [[ "$actions" != "$expected" ]]; then
  echo "Unexpected ACM certificate actions on upgrade from 1.1.x:" >&2
  echo "  got:      $actions" >&2
  echo "  expected: $expected" >&2
  exit 1
fi

echo 'ACM certificate upgrade plan passed: P-384 created, old certificate forgotten, none deleted.'
