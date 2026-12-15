# The On-Demand system group gives Karpenter and cluster services a place to run.
locals {
  eks_managed_node_groups = {
    system = {
      ami_type                       = "AL2023_x86_64_STANDARD"
      ami_release_version            = var.system_ami_release_version
      use_latest_ami_release_version = false
      iam_role_attach_cni_policy     = false
      capacity_type                  = "ON_DEMAND"
      instance_types                 = var.system_instance_types
      min_size                       = var.system_node_group_size.min
      max_size                       = var.system_node_group_size.max
      desired_size                   = var.system_node_group_size.desired
      subnet_ids                     = terraform_data.routed_private_subnets.output

      labels = { "workload-tier" = "system" }
      taints = {
        system = {
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }

      block_device_mappings = {
        root = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 20
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }
  }
}
