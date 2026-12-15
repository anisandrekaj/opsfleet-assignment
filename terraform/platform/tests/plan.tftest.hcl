mock_provider "aws" {
  mock_data "aws_eks_cluster" {
    defaults = {
      endpoint              = "https://cluster.example.test"
      certificate_authority = [{ data = "Y2E=" }]
      tags                  = { Project = "opsfleet-poc" }
    }
  }
}

mock_provider "helm" {}

variables {
  aws_account_id = "123456789012"
  aws_region     = "eu-west-1"
}

run "karpenter_plan" {
  command = plan

  assert {
    condition     = helm_release.karpenter.version == helm_release.karpenter_crds.version
    error_message = "The Karpenter controller and CRDs must install the same release."
  }

  assert {
    condition = alltrue([
      yamldecode(one(helm_release.karpenter.values)).podDisruptionBudget.maxUnavailable == 1,
      yamldecode(one(helm_release.karpenter.values)).controller.resources.requests.memory == "512Mi",
      one(yamldecode(one(helm_release.karpenter.values)).tolerations).key == "CriticalAddonsOnly",
      one(yamldecode(one(helm_release.karpenter.values)).tolerations).effect == "NoSchedule",
      !yamldecode(one(helm_release.node_pools.values)).onDemandFallback,
    ])
    error_message = "The controller must reserve capacity and retain disruption protection. The sandbox NodePools must remain Spot-only."
  }

  assert {
    condition = alltrue([
      data.aws_eks_cluster.current.name == var.cluster_name,
      data.aws_iam_instance_profile.karpenter.name == "Karpenter-${var.cluster_name}-node",
      data.aws_sqs_queue.karpenter.name == "Karpenter-${var.cluster_name}",
      helm_release.node_pools.name == "karpenter-node-pools",
    ])
    error_message = "The platform must discover the expected cluster, node identity, and interruption queue."
  }
}

run "production_on_demand_fallback" {
  command = plan
  variables { enable_on_demand_fallback = true }
  assert {
    condition     = yamldecode(one(helm_release.node_pools.values)).onDemandFallback
    error_message = "The production capacity policy must be passed to the NodePool chart."
  }
}

run "floating_karpenter_version_rejected" {
  command = plan

  variables {
    karpenter_version = "latest"
  }

  expect_failures = [var.karpenter_version]
}
