terraform {
  required_version = ">= 1.10, < 2.0"

  # Optional shared state. Terraform 1.10+ supports native S3 lockfiles.
  # backend "s3" {
  #   encrypt      = true
  #   use_lockfile = true
  # }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.59, < 7.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}
