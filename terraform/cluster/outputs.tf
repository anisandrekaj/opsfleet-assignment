output "cluster_name" {
  description = "Name of the proof-of-concept EKS cluster."
  value       = module.eks.cluster_name
}

output "aws_region" {
  description = "AWS Region of the cluster."
  value       = var.aws_region
}

output "vpc_id" {
  description = "ID of the dedicated VPC."
  value       = module.vpc.vpc_id
}

output "demo_namespace" {
  description = "Kubernetes namespace for the example workloads and optional developer access."
  value       = local.demo_namespace
}
