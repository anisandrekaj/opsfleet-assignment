# Opsfleet technical assignment

- [Terraform](terraform/README.md) provisions a dedicated AWS VPC and EKS cluster. Karpenter launches x86 and Graviton Spot nodes for the example workloads.
- [Architecture](architecture/README.md) describes the proposed AWS platform for Innovate Inc., including a high-level diagram and an implementation sequence.

The Terraform guide includes deployment, demo, and cleanup commands. The [local checks](terraform/README.md#local-checks) include reproducible Terraform plan tests that run without AWS credentials.
