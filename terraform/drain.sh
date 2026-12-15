#!/usr/bin/env bash
set -euo pipefail

terraform_cli=${TF:-terraform}
kubectl_cli=${KUBECTL:-kubectl}
shared_vars=-var-file=../terraform.tfvars
# Allow the 30-minute NodePool grace period plus time for finalizers.
drain_timeout=35m
mode=${1:-drain}
if ! resources=$("$terraform_cli" -chdir=platform state list 2>&1); then
  if [[ "$resources" != *'No state file was found'* ]]; then
    printf '%s\n' "$resources" >&2
    exit 1
  fi
  resources=""
fi

if [[ "$mode" == --verify-empty ]]; then
  if [[ "$resources" == *helm_release.* ]]; then
    printf 'Platform releases are still in state. Use make destroy.\n' >&2
    exit 1
  fi
elif [[ "$resources" != *helm_release.* ]]; then
  printf 'Platform state has no Helm releases. Verify the backend and restore lost state. See the README for cluster-only cleanup.\n' >&2
  exit 1
fi

settings=$(printf '%s\n' 'join(" ", [var.aws_account_id, var.aws_region, var.cluster_name])' | \
  "$terraform_cli" -chdir=platform console "$shared_vars")
read -r account region cluster <<< "${settings//\"/}"
caller=$(aws sts get-caller-identity --region "$region" --query Account --output text)
if [[ "$caller" != "$account" ]]; then
  printf 'The active AWS credentials must belong to the account in terraform.tfvars.\n' >&2
  exit 1
fi

state_cluster=$("$terraform_cli" -chdir=cluster output -raw cluster_name)
state_region=$("$terraform_cli" -chdir=cluster output -raw aws_region)
if [[ "$state_cluster" != "$cluster" || "$state_region" != "$region" ]]; then
  printf 'The cluster name and Region in terraform.tfvars must match the deployed cluster.\n' >&2
  exit 1
fi

vpc_id=$("$terraform_cli" -chdir=cluster output -raw vpc_id)
live_vpc=$(aws eks describe-cluster --name "$cluster" --region "$region" \
  --query cluster.resourcesVpcConfig.vpcId --output text)
if [[ "$live_vpc" != "$vpc_id" ]]; then
  printf 'The live EKS VPC differs from the cluster state. Cleanup stopped.\n' >&2
  exit 1
fi

kube_dir=$(mktemp -d)
kubeconfig=$kube_dir/config
trap 'rm -f -- "$kubeconfig"; rmdir -- "$kube_dir"' EXIT
aws eks update-kubeconfig --name "$cluster" --region "$region" \
  --alias opsfleet-cleanup --kubeconfig "$kubeconfig"

kube() {
  "$kubectl_cli" --kubeconfig "$kubeconfig" --context opsfleet-cleanup "$@"
}

nodepools_crd=$(kube get crd nodepools.karpenter.sh --ignore-not-found -o name)
nodeclaims_crd=$(kube get crd nodeclaims.karpenter.sh --ignore-not-found -o name)
if [[ "$mode" == --verify-empty ]]; then
  controller=$(kube -n kube-system get deployment karpenter --ignore-not-found -o name)
  nodes=$(kube get nodes -l karpenter.sh/nodepool -o name)
  instances=$(aws ec2 describe-instances --region "$region" --filters \
    "Name=vpc-id,Values=$vpc_id" 'Name=tag-key,Values=karpenter.sh/nodepool' \
    'Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down' \
    --query 'length(Reservations[].Instances[])' --output text)
  if [[ -n "$nodepools_crd$nodeclaims_crd$controller$nodes" || "$instances" != 0 ]]; then
    printf 'Karpenter resources remain. Recover the platform state before deleting EKS.\n' >&2
    exit 1
  fi
  printf 'Verified no Karpenter CRDs for pools or claims, controller, nodes or tagged instances.\n'
  exit 0
fi

namespace=$("$terraform_cli" -chdir=cluster output -raw demo_namespace)
read -r -p "Type $cluster to delete its example namespace and drain Karpenter nodes: " confirmation
if [[ "$confirmation" != "$cluster" ]]; then
  printf 'Cluster name did not match. Cleanup stopped.\n' >&2
  exit 1
fi

kube delete namespace "$namespace" --ignore-not-found --timeout=5m
if [[ -n "$nodepools_crd" ]]; then
  kube delete nodepool -l app.kubernetes.io/instance=karpenter-node-pools --ignore-not-found --timeout="$drain_timeout"
  # Older installs used the same Spot pool names without release labels.
  kube delete nodepool spot-amd64 spot-arm64 --ignore-not-found --timeout="$drain_timeout"
fi

if [[ -n "$nodeclaims_crd" ]]; then
  claims=$(kube get nodeclaims -o name)
  if [[ -n "$claims" ]] && ! kube wait --for=delete nodeclaims --all --timeout="$drain_timeout"; then
    claims=$(kube get nodeclaims -o name)
    test -z "$claims"
  fi
fi
