locals {
  resource_tags = merge(var.tags, {
    Project     = var.cluster_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  })
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = local.resource_tags
  }
}
