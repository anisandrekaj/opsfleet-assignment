locals {
  karpenter_chart = "oci://public.ecr.aws/karpenter"
}

resource "helm_release" "karpenter_crds" {
  name       = "karpenter-crd"
  repository = local.karpenter_chart
  chart      = "karpenter-crd"
  version    = var.karpenter_version
  namespace  = "kube-system"

  wait    = true
  timeout = 600
}

resource "helm_release" "karpenter" {
  name       = "karpenter"
  repository = local.karpenter_chart
  chart      = "karpenter"
  version    = var.karpenter_version
  namespace  = "kube-system"
  skip_crds  = true

  wait    = true
  timeout = 600

  values = [yamlencode({
    replicas = 2
    podDisruptionBudget = {
      maxUnavailable = 1
    }
    controller = {
      resources = {
        requests = {
          cpu    = "250m"
          memory = "512Mi"
        }
      }
    }
    nodeSelector = {
      "kubernetes.io/os" = "linux"
      "workload-tier"    = "system"
    }
    tolerations = [{
      key      = "CriticalAddonsOnly"
      operator = "Exists"
      effect   = "NoSchedule"
    }]
    serviceAccount = {
      name = "karpenter"
    }
    settings = {
      clusterName       = var.cluster_name
      clusterEndpoint   = data.aws_eks_cluster.current.endpoint
      eksControlPlane   = true
      interruptionQueue = data.aws_sqs_queue.karpenter.name
    }
  })]

  depends_on = [helm_release.karpenter_crds]
}
