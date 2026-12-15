locals {
  private_api_ingress_rules = {
    for cidr in var.private_api_access_cidrs : "private-api-${cidr}" => {
      description = "HTTPS from a trusted runner network"
      type        = "ingress"
      protocol    = "tcp"
      from_port   = 443
      to_port     = 443
      cidr_blocks = [cidr]
    }
  }
  eks_addons = {
    for name, version in var.eks_addon_versions : name => {
      addon_version  = version
      before_compute = contains(["vpc-cni", "eks-pod-identity-agent"], name)
      most_recent    = false
      # Reference the attachment so the policy is in place when EKS associates aws-node.
      pod_identity_association = name == "vpc-cni" ? [{
        service_account = "aws-node"
        role_arn        = "arn:${data.aws_partition.current.partition}:iam::${var.aws_account_id}:role/${aws_iam_role_policy_attachment.vpc_cni.role}"
      }] : []
    }
  }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  endpoint_private_access         = true
  endpoint_public_access          = length(var.api_access_cidrs) > 0
  endpoint_public_access_cidrs    = var.api_access_cidrs
  security_group_additional_rules = local.private_api_ingress_rules

  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = local.use_creator_admin
  access_entries                           = local.cluster_access_entries
  enable_irsa                              = false
  upgrade_policy                           = { support_type = "STANDARD" }
  cloudwatch_log_group_retention_in_days   = var.log_retention_days

  node_security_group_tags = local.discovery_tags

  addons = local.eks_addons

  eks_managed_node_groups = local.eks_managed_node_groups

  depends_on = [data.aws_iam_session_context.terraform]
}
