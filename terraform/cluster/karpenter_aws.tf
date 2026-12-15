# Karpenter's AWS roles, Pod Identity association, and Spot interruption infrastructure.
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "21.30.2"

  cluster_name                    = module.eks.cluster_name
  namespace                       = "kube-system"
  service_account                 = "karpenter"
  create_pod_identity_association = true
  create_instance_profile         = true
  node_iam_role_name              = "Karpenter-${var.cluster_name}-node"
  node_iam_role_use_name_prefix   = false
  node_iam_role_attach_cni_policy = false
  enable_spot_termination         = true
  queue_name                      = "Karpenter-${var.cluster_name}"
}
