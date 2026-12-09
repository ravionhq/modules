terraform {
  required_version = ">= 1.10.0"

  cloud {}

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # 6.75 is the first release that accepts Lambda function timeouts above
      # 900 seconds (needed for the 30-minute on-demand timeout).
      version = ">= 6.75"
    }
  }
}
