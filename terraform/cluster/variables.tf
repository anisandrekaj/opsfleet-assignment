variable "aws_account_id" {
  description = "AWS account ID of the sandbox that will own the proof of concept."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Enter the 12-digit AWS account ID."
  }
}

variable "aws_region" {
  description = "AWS Region for the VPC and EKS cluster. Choose a Region with at least three standard Availability Zones."
  type        = string
  nullable    = false
}

variable "cluster_name" {
  description = "EKS cluster name, also used to scope Karpenter discovery."
  type        = string
  default     = "opsfleet-poc"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,28}[a-z0-9]$", var.cluster_name))
    error_message = "Use 2 to 30 lowercase letters, digits or hyphens, beginning with a letter and ending with a digit or letter."
  }
}

variable "environment" {
  description = "Environment name used in AWS resource tags."
  type        = string
  default     = "poc"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,29}$", var.environment))
    error_message = "Use up to 30 lowercase letters, digits, or hyphens, beginning with a letter."
  }

  validation {
    condition = !contains(["prod", "production"], var.environment) || (
      length(var.api_access_cidrs) == 0 &&
      length(var.cluster_access.admin_role_arns) > 0 &&
      var.nat_gateway_per_az &&
      var.enable_vpc_flow_logs
    )
    error_message = "Production requires a private-only API, explicit administrator roles, one NAT gateway per AZ and VPC Flow Logs."
  }
}

variable "tags" {
  description = "Additional AWS resource tags, such as Owner and CostCenter."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.tags :
      value != null &&
      trimspace(key) != "" &&
      !startswith(lower(key), "aws:") &&
      !startswith(key, "kubernetes.io/cluster") &&
      !contains(["eks:eks-cluster-name", "karpenter.sh/discovery", "karpenter.sh/nodepool", "karpenter.sh/nodeclaim", "karpenter.k8s.aws/ec2nodeclass"], key)
    ])
    error_message = "Use non-empty tag keys, string values, and keys outside the AWS and Karpenter reserved keys."
  }
}

variable "vpc_cidr" {
  description = "IPv4 VPC CIDR, between /16 and /20 to fit the private and public subnet layout."
  type        = string
  nullable    = false

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && can(regex("/(16|17|18|19|20)$", var.vpc_cidr))
    error_message = "Supply an IPv4 VPC CIDR with a prefix length between /16 and /20."
  }
}

variable "nat_gateway_per_az" {
  description = "Use one NAT gateway per AZ. The default uses one shared NAT gateway for the POC."
  type        = bool
  default     = false
  nullable    = false
}

variable "api_access_cidrs" {
  description = "Trusted public IPv4 CIDRs for the Kubernetes API. An empty list disables its public endpoint."
  type        = list(string)
  nullable    = false

  validation {
    condition = alltrue([
      for cidr in var.api_access_cidrs : try(cidrnetmask(cidr) != "0.0.0.0", false)
    ])
    error_message = "Supply trusted IPv4 CIDRs or an empty list for private-only access. A /0 is prohibited."
  }
}

variable "private_api_access_cidrs" {
  description = "IPv4 CIDRs of trusted runners with network connectivity to the private Kubernetes API endpoint."
  type        = set(string)
  default     = []
  nullable    = false

  validation {
    condition = alltrue([
      for cidr in var.private_api_access_cidrs : try(cidrnetmask(cidr) != "0.0.0.0", false)
    ]) && (length(var.api_access_cidrs) > 0 || length(var.private_api_access_cidrs) > 0)
    error_message = "A private-only API needs at least one trusted runner IPv4 CIDR. A /0 is prohibited."
  }
}

variable "cluster_access" {
  description = "Optional EKS IAM role ARNs for cluster administration and editing workloads in the demo namespace."
  type = object({
    allow_creator_admin = optional(bool, true)
    admin_role_arns     = optional(set(string), [])
    developer_role_arns = optional(set(string), [])
  })
  default  = {}
  nullable = false

  validation {
    condition = alltrue([
      for arn in setunion(var.cluster_access.admin_role_arns, var.cluster_access.developer_role_arns) :
      can(regex("^arn:[^:]+:iam::[0-9]{12}:role/[^[:space:]]+$", arn))
    ])
    error_message = "Use IAM role ARNs for EKS access entries."
  }

  validation {
    condition     = length(setintersection(var.cluster_access.admin_role_arns, var.cluster_access.developer_role_arns)) == 0
    error_message = "Administrator and developer roles must be distinct."
  }

  validation {
    condition     = var.cluster_access.allow_creator_admin || length(var.cluster_access.admin_role_arns) > 0
    error_message = "Supply at least one administrator role when creator administrator access is disabled."
  }
}

variable "kubernetes_version" {
  description = "EKS Kubernetes minor version. Review Karpenter and AMI compatibility before changing this value."
  type        = string
  default     = "1.37"
  nullable    = false

  validation {
    condition     = can(regex("^1\\.[0-9]+$", var.kubernetes_version))
    error_message = "Use a Kubernetes minor version such as 1.37."
  }
}

variable "eks_addon_versions" {
  description = "Exact EKS add-on versions tested with Kubernetes 1.37. Review compatibility before changing Kubernetes or these pins."
  type = object({
    vpc-cni                = string
    eks-pod-identity-agent = string
    coredns                = string
    kube-proxy             = string
  })
  default = {
    vpc-cni                = "v1.23.3-eksbuild.3"
    eks-pod-identity-agent = "v1.5.0-eksbuild.3"
    coredns                = "v1.14.7-eksbuild.44"
    kube-proxy             = "v1.37.0-eksbuild.48"
  }
  nullable = false

  validation {
    condition = alltrue([
      for version in values(var.eks_addon_versions) : can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+-eksbuild\\.[0-9]+$", version))
    ]) && try(startswith(var.eks_addon_versions.kube-proxy, "v${var.kubernetes_version}."), false)
    error_message = "Use exact EKS add-on build versions. The kube-proxy pin must match the Kubernetes minor version."
  }
}

variable "system_ami_release_version" {
  description = "Pinned EKS-optimized AL2023 x86-64 release for the managed system group."
  type        = string
  default     = "1.37.3-20261210"
  nullable    = false

  validation {
    condition     = can(regex("^1\\.[0-9]+\\.[0-9]+-[0-9]{8}$", var.system_ami_release_version)) && startswith(var.system_ami_release_version, "${var.kubernetes_version}.")
    error_message = "Pin a system AMI release for the selected Kubernetes minor, for example 1.37.3-20261210."
  }
}

variable "system_instance_types" {
  description = "On-Demand x86-64 instance types for the managed system group."
  type        = list(string)
  default     = ["m6i.large", "m7i.large"]
  nullable    = false

  validation {
    condition     = length(var.system_instance_types) > 0
    error_message = "Supply at least one x86-64 instance type for the system group."
  }
}

variable "system_node_group_size" {
  description = "Minimum, initial desired, and maximum size of the managed On-Demand system group."
  type = object({
    min     = number
    desired = number
    max     = number
  })
  default  = { min = 2, desired = 2, max = 2 }
  nullable = false

  validation {
    condition = try(alltrue([
      for size in values(var.system_node_group_size) : size == floor(size)
      ]) && var.system_node_group_size.min >= 2 &&
      var.system_node_group_size.min <= var.system_node_group_size.desired &&
    var.system_node_group_size.desired <= var.system_node_group_size.max, false)
    error_message = "Supply whole node counts with 2 <= min <= desired <= max."
  }
}

variable "enable_vpc_flow_logs" {
  description = "Publish VPC Flow Logs to CloudWatch Logs."
  type        = bool
  default     = false
  nullable    = false
}

variable "log_retention_days" {
  description = "CloudWatch retention for EKS control-plane logs and VPC Flow Logs when enabled."
  type        = number
  default     = 14
  nullable    = false

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "Use a supported CloudWatch Logs retention period in days."
  }
}
