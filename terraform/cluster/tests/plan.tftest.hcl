mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:role/opsfleet-poc"
    }
  }

  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }

  mock_data "aws_region" {
    defaults = { region = "eu-west-1", name = "eu-west-1" }
  }

  mock_data "aws_iam_session_context" {
    defaults = { issuer_arn = "arn:aws:iam::123456789012:role/opsfleet-poc" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "tls" {}
mock_provider "cloudinit" {}
mock_provider "time" {}
mock_provider "null" {}

variables {
  aws_account_id   = "123456789012"
  aws_region       = "eu-west-1"
  vpc_cidr         = "10.40.0.0/16"
  api_access_cidrs = ["203.0.113.10/32"]
}

run "initial_plan" {
  command = plan

  assert {
    condition     = length(local.private_api_ingress_rules) == 0 && length(module.vpc.natgw_ids) == 1 && local.use_creator_admin
    error_message = "The sandbox uses a fixed public allowlist, one NAT gateway, and creator administrator access by default."
  }

  assert {
    condition = alltrue([
      for name, addon in local.eks_addons : addon.addon_version == var.eks_addon_versions[name] && !addon.most_recent
    ])
    error_message = "All EKS managed add-ons must retain exact build pins."
  }

  assert {
    condition     = length(local.zones) == 3 && length(local.discovery_tags) == 1
    error_message = "The POC must span three discovery-enabled Availability Zones."
  }

  assert {
    condition = alltrue([
      !local.eks_managed_node_groups.system.use_latest_ami_release_version,
      local.eks_managed_node_groups.system.ami_release_version == var.system_ami_release_version,
      local.eks_managed_node_groups.system.taints.system.key == "CriticalAddonsOnly",
      local.eks_managed_node_groups.system.taints.system.effect == "NO_SCHEDULE",
      !local.eks_managed_node_groups.system.iam_role_attach_cni_policy,
      local.eks_addons["eks-pod-identity-agent"].before_compute,
      local.eks_addons["vpc-cni"].before_compute,
      one(module.eks.cluster_addons["vpc-cni"].pod_identity_association).service_account == "aws-node",
    ])
    error_message = "System nodes need a pinned release, a dedicated taint and VPC CNI credentials through Pod Identity."
  }

  assert {
    condition = alltrue([
      module.karpenter.instance_profile_name == "Karpenter-${var.cluster_name}-node",
      module.karpenter.queue_name == "Karpenter-${var.cluster_name}",
      module.karpenter.service_account == "karpenter",
    ])
    error_message = "The AWS-side names must match the independent platform lookups and service account."
  }

  assert {
    condition = length(output.demo_namespace) > 0 && alltrue([
      for manifest in ["examples/amd64.yaml", "examples/arm64.yaml"] :
      !contains(keys(yamldecode(file("../${manifest}")).metadata), "namespace")
    ])
    error_message = "The namespace output must be set and demo manifests must defer to kubectl's namespace."
  }
}

run "private_api_requires_runner_network" {
  command = plan

  variables {
    api_access_cidrs = []
  }

  expect_failures = [var.private_api_access_cidrs]
}

run "open_kubernetes_api_rejected" {
  command = plan

  variables {
    api_access_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.api_access_cidrs]
}

run "zero_prefix_with_padding_rejected" {
  command = plan
  variables {
    api_access_cidrs = ["0.0.0.0/00"]
  }
  expect_failures = [var.api_access_cidrs]
}

run "narrow_vpc_rejected" {
  command = plan
  variables {
    vpc_cidr = "10.10.0.0/21"
  }
  expect_failures = [var.vpc_cidr]
}

run "explicit_admin_and_namespaced_developer" {
  command = plan
  variables {
    vpc_cidr                 = "10.50.0.0/20"
    api_access_cidrs         = []
    private_api_access_cidrs = ["10.50.0.0/24"]
    nat_gateway_per_az       = true
    enable_vpc_flow_logs     = true
    log_retention_days       = 90
    system_node_group_size   = { min = 3, desired = 3, max = 5 }
    environment              = "production"
    tags                     = { Owner = "platform" }
    cluster_access = {
      allow_creator_admin = false
      admin_role_arns     = ["arn:aws:iam::123456789012:role/opsfleet-poc"]
      developer_role_arns = ["arn:aws:iam::123456789012:role/opsfleet-developer"]
    }
  }
  assert {
    condition = alltrue([
      one(values(local.private_api_ingress_rules)).from_port == 443,
      one(one(values(local.private_api_ingress_rules)).cidr_blocks) == "10.50.0.0/24",
      length(module.vpc.natgw_ids) == 3,
      module.vpc.vpc_flow_log_destination_type == "cloud-watch-logs",
      local.eks_managed_node_groups.system.max_size == 5,
    ])
    error_message = "Production settings must allow the private runner, route NAT per AZ, capture flow logs, and support system node scaling."
  }
  assert {
    condition     = local.use_explicit_admins && !local.use_creator_admin && local.resource_tags.Environment == "production" && local.resource_tags.Owner == "platform"
    error_message = "Explicit access and resource tags must be derived from the provided inputs."
  }
  assert {
    condition = alltrue([
      local.cluster_access_entries["arn:aws:iam::123456789012:role/opsfleet-poc"].policy_associations.admin.access_scope.type == "cluster",
      local.cluster_access_entries["arn:aws:iam::123456789012:role/opsfleet-developer"].policy_associations.developer.access_scope.type == "namespace",
      one(local.cluster_access_entries["arn:aws:iam::123456789012:role/opsfleet-developer"].policy_associations.developer.access_scope.namespaces) == output.demo_namespace,
    ])
    error_message = "Developers must be scoped to the demo namespace."
  }
}

run "creator_access_disabled_requires_admin" {
  command = plan
  variables {
    cluster_access = { allow_creator_admin = false }
  }
  expect_failures = [var.cluster_access]
}

run "production_rejects_sandbox_defaults" {
  command = plan
  variables { environment = "production" }
  expect_failures = [var.environment]
}

run "prod_requires_admin_even_with_private_network" {
  command = plan
  variables {
    environment              = "prod"
    api_access_cidrs         = []
    private_api_access_cidrs = ["10.40.10.0/24"]
    nat_gateway_per_az       = true
    enable_vpc_flow_logs     = true
  }
  expect_failures = [var.environment]
}

run "discovery_tag_reserved" {
  command = plan
  variables { tags = { "karpenter.sh/discovery" = "opsfleet-poc" } }
  expect_failures = [var.tags]
}

run "floating_system_ami_rejected" {
  command = plan
  variables { system_ami_release_version = "latest" }
  expect_failures = [var.system_ami_release_version]
}

run "kubernetes_upgrade_requires_matching_addon_pin" {
  command = plan
  variables {
    kubernetes_version = "1.38"
  }
  expect_failures = [var.eks_addon_versions, var.system_ami_release_version]
}

run "explicit_roles_cannot_lock_out_operator" {
  command = plan
  variables {
    cluster_access = {
      admin_role_arns = ["arn:aws:iam::123456789012:role/other-admin"]
    }
  }
  expect_failures = [data.aws_iam_session_context.terraform]
}

run "bootstrap_operator_cannot_be_a_developer" {
  command = plan
  variables {
    cluster_access = {
      developer_role_arns = ["arn:aws:iam::123456789012:role/opsfleet-poc"]
    }
  }
  expect_failures = [data.aws_iam_session_context.terraform]
}
