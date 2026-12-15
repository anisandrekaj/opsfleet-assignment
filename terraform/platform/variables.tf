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

variable "spot_instance_types" {
  description = "Optional Spot instance type allowlists keyed by amd64 or arm64. An architecture with no entry uses the chart's family and size requirements."
  type        = map(list(string))
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for arch, types in var.spot_instance_types : contains(["amd64", "arm64"], arch) && try(length(types) > 0, false)
    ])
    error_message = "Use amd64 or arm64 as each key and supply at least one instance type per key."
  }
}

variable "enable_on_demand_fallback" {
  description = "Add lower-weight On-Demand NodePools for workloads that can run on either capacity type."
  type        = bool
  default     = false
  nullable    = false
}

variable "karpenter_version" {
  description = "Exact Helm chart version shared by the Karpenter controller and CRDs."
  type        = string
  default     = "1.15.4"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.karpenter_version))
    error_message = "Use an exact Karpenter chart version such as 1.15.4."
  }
}

variable "karpenter_ami_alias" {
  description = "Pinned Amazon Linux 2023 EKS AMI release for Karpenter nodes."
  type        = string
  default     = "al2023@v20261119"

  validation {
    condition     = can(regex("^al2023@v[0-9]{8}$", var.karpenter_ami_alias))
    error_message = "Use a pinned AL2023 alias such as al2023@v20261119."
  }
}
