locals {
  demo_namespace      = "architecture-demo"
  use_explicit_admins = length(var.cluster_access.admin_role_arns) > 0
  use_creator_admin   = var.cluster_access.allow_creator_admin && !local.use_explicit_admins
  configure_access    = local.use_explicit_admins || length(var.cluster_access.developer_role_arns) > 0
  eks_policy_arn_base = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy"

  cluster_access_entries = merge(
    {
      for role_arn in var.cluster_access.admin_role_arns : role_arn => {
        principal_arn = role_arn
        policy_associations = {
          admin = {
            policy_arn   = "${local.eks_policy_arn_base}/AmazonEKSClusterAdminPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
    {
      for role_arn in var.cluster_access.developer_role_arns : role_arn => {
        principal_arn = role_arn
        policy_associations = {
          developer = {
            policy_arn = "${local.eks_policy_arn_base}/AmazonEKSEditPolicy"
            access_scope = {
              type       = "namespace"
              namespaces = [local.demo_namespace]
            }
          }
        }
      }
    },
  )
}

data "aws_partition" "current" {}

data "aws_caller_identity" "terraform" {
  count = local.configure_access ? 1 : 0
}

data "aws_iam_session_context" "terraform" {
  count = local.configure_access ? 1 : 0
  arn   = data.aws_caller_identity.terraform[count.index].arn

  # make apply uses one AWS identity across the cluster and platform roots.
  lifecycle {
    postcondition {
      condition = local.use_explicit_admins ? (
        contains(var.cluster_access.admin_role_arns, self.issuer_arn)
        ) : (
        !contains(var.cluster_access.developer_role_arns, self.issuer_arn)
      )
      error_message = "The Terraform and Helm operator must be listed as an administrator when explicit admin roles are supplied, and must be distinct from developer roles."
    }
  }
}
