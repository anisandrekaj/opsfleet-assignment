locals {
  node_chart_path = "${path.module}/karpenter-config"
}

resource "helm_release" "node_pools" {
  name      = "karpenter-node-pools"
  chart     = local.node_chart_path
  version   = yamldecode(file("${local.node_chart_path}/Chart.yaml")).version
  namespace = "kube-system"

  wait    = true
  timeout = 600

  values = [yamlencode({
    clusterName      = var.cluster_name
    instanceProfile  = data.aws_iam_instance_profile.karpenter.name
    amiAlias         = var.karpenter_ami_alias
    resourceTags     = data.aws_eks_cluster.current.tags
    instanceTypes    = var.spot_instance_types
    onDemandFallback = var.enable_on_demand_fallback

    # Helm's Terraform provider does not track edits to local chart files.
    chartHash = sha256(join("", [
      for path in sort(tolist(fileset(local.node_chart_path, "**"))) :
      filesha256("${local.node_chart_path}/${path}")
    ]))
  })]

  depends_on = [helm_release.karpenter]
}
