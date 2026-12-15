provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

data "aws_eks_cluster" "current" {
  name = var.cluster_name
}

data "aws_iam_instance_profile" "karpenter" {
  name = "Karpenter-${var.cluster_name}-node"
}

data "aws_sqs_queue" "karpenter" {
  name = "Karpenter-${var.cluster_name}"
}

provider "helm" {
  kubernetes = {
    host                   = data.aws_eks_cluster.current.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.current.certificate_authority[0].data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", var.cluster_name, "--region", var.aws_region]
    }
  }
}
