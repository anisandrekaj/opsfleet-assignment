data "aws_availability_zones" "standard" {
  state = "available"

  filter {
    name   = "zone-type"
    values = ["availability-zone"]
  }
}

locals {
  zones          = slice(sort(data.aws_availability_zones.standard.names), 0, 3)
  discovery_tags = { "karpenter.sh/discovery" = var.cluster_name }
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name            = var.cluster_name
  cidr            = var.vpc_cidr
  azs             = local.zones
  private_subnets = [for i in range(3) : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i in range(3) : cidrsubnet(var.vpc_cidr, 8, 240 + i)]

  enable_nat_gateway     = true
  single_nat_gateway     = !var.nat_gateway_per_az
  one_nat_gateway_per_az = var.nat_gateway_per_az

  enable_flow_log                                 = var.enable_vpc_flow_logs
  create_flow_log_cloudwatch_log_group            = var.enable_vpc_flow_logs
  create_flow_log_cloudwatch_iam_role             = var.enable_vpc_flow_logs
  flow_log_cloudwatch_log_group_retention_in_days = var.log_retention_days
  flow_log_cloudwatch_iam_role_conditions = [
    { test = "StringEquals", variable = "aws:SourceAccount", values = [var.aws_account_id] }
  ]

  private_subnet_tags = local.discovery_tags
}

# The node group needs both the subnets and working NAT routes at bootstrap.
resource "terraform_data" "routed_private_subnets" {
  input = module.vpc.private_subnets

  depends_on = [module.vpc]
}
