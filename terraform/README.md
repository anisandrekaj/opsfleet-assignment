# Amazon EKS with Karpenter and Graviton

Terraform creates a dedicated VPC across three Availability Zones in `eu-west-1` and deploys Amazon EKS 1.37 with Karpenter 1.15.4. A managed group of two On-Demand nodes hosts the Karpenter controller and provides baseline capacity for cluster services. Karpenter provisions Linux Spot nodes from two pools:

| NodePool | Kubernetes architecture | EC2 capacity |
| --- | --- | --- |
| `spot-amd64` | `amd64` (x86-64) | Intel or AMD Spot |
| `spot-arm64` | `arm64` | AWS Graviton Spot |

Both pools start at zero nodes and use multiple general-purpose, compute-optimized and memory-optimized families across the available zones. Karpenter consolidates empty or underutilized nodes and receives interruption events through EventBridge and SQS. Each pool has a 32-vCPU limit. A workload that explicitly requests Spot can remain Pending when compatible capacity is scarce.

## Terraform roots

- [`cluster/`](cluster/) owns the VPC, EKS, managed add-ons, access entries, and On-Demand system nodes. It also creates Karpenter's Pod Identity, worker instance profile, and Spot interruption queue and rules.
- [`platform/`](platform/) owns the Karpenter CRDs, controller, and the two Spot NodePools. It looks up EKS by name and discovers the named instance profile and queue in AWS. Helm connects to an existing cluster, so you can plan and apply Karpenter changes independently.

Each root has its own local state. The [Makefile](Makefile) deploys the cluster first and removes the platform first during cleanup.

The managed group uses the `CriticalAddonsOnly=true:NoSchedule` taint. Karpenter tolerates it and selects the system group. The EKS networking and DNS add-ons also tolerate it. Ordinary workloads trigger Karpenter provisioning when they need capacity. A dedicated Pod Identity role grants the VPC CNI policy to `kube-system/aws-node` in this cluster. The `karpenter.sh/discovery` tag is reserved for private subnets and the node security group.

## Local checks

Run from `terraform/` with Terraform 1.10 or later. The checks format-check and validate both roots and run their mocked plan tests without AWS credentials or a Kubernetes cluster.

```bash
make check
```

## Deploy

Use an AWS sandbox, Terraform 1.10 or later, `make`, AWS CLI v2, and a `kubectl` client within one minor version of the selected EKS version. The AWS identity needs permission to provision and delete VPC, EC2, EKS, IAM, KMS, CloudWatch Logs, SQS, and EventBridge resources. Include permissions to pass the CNI and Karpenter roles to EKS, manage Pod Identity associations, and read add-on metadata.

From `terraform/`, copy the shared example and fill in the sandbox account ID. Both roots read the name and Region from that file. `make` uses `cluster/terraform.tfvars.example` for the network settings unless you provide `cluster/terraform.tfvars`.

```bash
cp terraform.tfvars.example terraform.tfvars
# Set aws_account_id to the sandbox account ID.
export AWS_PROFILE=opsfleet-sandbox
export AWS_REGION=eu-west-1
aws sts get-caller-identity --profile "$AWS_PROFILE" --region "$AWS_REGION"
```

Run `make configure-access` once from the sandbox runner, or set `api_access_cidrs` to your trusted IPv4 CIDRs in `cluster/terraform.tfvars`. The convenience command uses the AWS public IPv4 lookup and writes a local, Git-ignored `cluster/api-access.auto.tfvars` with that address as a `/32`. The file persists across runs, and the command preserves it if it already exists. Review the allowlist before applying. If your egress IP changes, edit the file and run `make apply-cluster` before connecting to the API again.

Confirm the caller account matches the shared input. On a first-use Spot account, ensure the AWS service-linked role `AWSServiceRoleForEC2Spot` exists. An administrator can create it with `aws iam create-service-linked-role --aws-service-name spot.amazonaws.com --profile "$AWS_PROFILE" --region "$AWS_REGION"`. AWS manages this account-wide role separately from the stack.

If your sandbox limits instance types, copy `cluster/terraform.tfvars.example` and `platform/terraform.tfvars.example` to `terraform.tfvars` in their respective directories. Set `system_instance_types` in the cluster and `spot_instance_types` in the platform. Verify the types support the corresponding architecture and purchase option in your Region.

```bash
make apply
```

Review and approve each Terraform preview. The cluster apply has to finish before the platform apply begins. The cluster creator receives EKS administrator access by default. Keep local state and plan files private. The baseline spend is the EKS control plane, two On-Demand instances and a NAT gateway, plus usage charges.

For a Karpenter-only update, set `karpenter_version` in `platform/terraform.tfvars` and run `make apply-platform`. Review the version compatibility and both Helm changes before approving the plan. The controller runs with resource requests and a disruption budget of one unavailable replica.

### Optional administrator and developer access

Set `cluster_access.admin_role_arns` to grant cluster administration to existing IAM roles, such as an IAM Identity Center administrator role. When you supply an explicit administrator list, include the IAM role behind the `AWS_PROFILE` used for Terraform and Helm. Terraform checks the caller's role before provisioning.

Set `cluster_access.developer_role_arns` to grant edit access in the namespace returned by `terraform -chdir=cluster output -raw demo_namespace`. The administrator creates that namespace before developers can use it for sample workloads. Each developer's IAM role also needs `eks:DescribeCluster` on the cluster ARN to run `aws eks update-kubeconfig`. Grant that IAM permission separately. [EKS access policies](https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html) · [EKS kubeconfig permissions](https://docs.aws.amazon.com/eks/latest/userguide/create-kubeconfig.html)

## Demonstrate both architectures

The administrator configures access, verifies Karpenter, and creates the namespace.

```bash
cluster="$(terraform -chdir=cluster output -raw cluster_name)"
region="$(terraform -chdir=cluster output -raw aws_region)"
namespace="$(terraform -chdir=cluster output -raw demo_namespace)"
context="${cluster}-${region}"
aws eks update-kubeconfig --name "$cluster" --region "$region" \
  --profile "$AWS_PROFILE" --alias "$context"

kubectl --context "$context" -n kube-system rollout status daemonset/eks-pod-identity-agent --timeout=5m
kubectl --context "$context" -n kube-system rollout status daemonset/aws-node --timeout=5m
kubectl --context "$context" -n kube-system rollout status deployment/coredns --timeout=5m
kubectl --context "$context" -n kube-system rollout status deployment/karpenter --timeout=5m
kubectl --context "$context" wait --for=condition=Ready ec2nodeclass/private-al2023 --timeout=5m
kubectl --context "$context" wait --for=condition=Ready nodepool/spot-amd64 nodepool/spot-arm64 --timeout=5m
kubectl --context "$context" create namespace "$namespace" --dry-run=client -o yaml | \
  kubectl --context "$context" apply -f -
```

Developers can use their own AWS profile with the same kubeconfig command. Get the cluster name, region, and namespace from the administrator and set `cluster`, `region`, `namespace`, and `context` as above. Run the examples from `terraform/`.

```bash
kubectl --context "$context" -n "$namespace" apply -f examples/amd64.yaml -f examples/arm64.yaml

kubectl --context "$context" -n "$namespace" rollout status deployment/demo-amd64 --timeout=10m
kubectl --context "$context" -n "$namespace" rollout status deployment/demo-arm64 --timeout=10m
kubectl --context "$context" -n "$namespace" get pods -o wide
kubectl --context "$context" -n "$namespace" logs deployment/demo-amd64
kubectl --context "$context" -n "$namespace" logs deployment/demo-arm64
```

The expected logs are `x86_64` and `aarch64`, respectively. The administrator can confirm Spot capacity using node labels.

```bash
kubectl --context "$context" get nodes -l karpenter.sh/nodepool \
  -L kubernetes.io/arch,karpenter.sh/capacity-type,node.kubernetes.io/instance-type
```

For your own Deployment, set `spec.template.spec.nodeSelector` with `kubernetes.io/arch: amd64` or `arm64`. A standalone Pod uses `spec.nodeSelector`. Add `karpenter.sh/capacity-type: spot` to require Karpenter Spot capacity, and use an image that supports the target architecture. The examples share a multi-architecture image.

If provisioning stalls, start with `kubectl --context "$context" -n "$namespace" describe pods`. An administrator can inspect NodeClaims and the Karpenter controller logs in `kube-system`. Check the EC2 Spot vCPU quota and selected Region's capacity if the events indicate launch failures.

## Clean up

From `terraform/`, run:

```bash
make destroy
```

Cleanup uses the AWS CLI credential chain. It checks platform state, the AWS account, cluster name, Region and live VPC before asking you to type the cluster name. It deletes the demo namespace and drains the release's NodePools. Each pool and NodeClaim wait allows 35 minutes for the 30-minute grace period and finalizers. Review and approve the platform and cluster destroy plans in order. Verify that no test instances, NAT gateway, or Elastic IP remain.

If platform state is missing or contains no Helm releases, `make destroy` stops. Check the backend, workspace and state keys first. Restore lost state before retrying. If the platform was never installed or its teardown already succeeded, `make destroy-cluster-only` checks the reachable cluster and VPC for the controller, NodePool and NodeClaim CRDs, Karpenter nodes and tagged EC2 instances. It stops on a failed lookup or remaining resources. If EKS has already been deleted, inspect the remaining cluster state and review a cluster-only Terraform destroy plan directly.

If a subnet dependency blocks VPC deletion, inspect the network interfaces in the VPC. Before removing a detached interface, verify it belongs to a terminated node from this cluster and has no attachment.

## Production settings

Setting `environment` to `prod` or `production` requires explicit admin roles, a private-only API with a trusted runner network, a NAT gateway per AZ and VPC Flow Logs.

Use [the production cluster inputs](cluster/production.tfvars.example) as an example for `cluster/terraform.tfvars`. Set the account, Region, and a unique cluster name in the shared `terraform.tfvars`. Replace the example roles, CIDRs, and tags with approved values. The example uses explicit deployer and break-glass roles, a private-only API, a NAT gateway per Availability Zone, VPC Flow Logs, and 90-day CloudWatch retention. The Helm and kubectl runner needs a routed path to the VPC and its source network must be covered by `private_api_access_cidrs`. [EKS private endpoint](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html) · [NAT gateway resiliency](https://docs.aws.amazon.com/vpc/latest/userguide/nat-gateway-basics.html)

Set `enable_on_demand_fallback = true` in [the platform inputs](platform/terraform.tfvars.example) to add lower-weight On-Demand pools. The demo deployments explicitly select Spot and continue to test Spot on both architectures. The production example starts three On-Demand system nodes and permits up to five. Automatic scaling of the managed system group requires a separate scaler. [Karpenter NodePool weighting](https://karpenter.sh/docs/concepts/scheduling/#weighted-nodepools)

For an existing system group, Terraform uses `system_node_group_size.desired` at creation and then leaves the live desired count to EKS or a scaler. Before changing the range, bring the live desired count inside the new bounds. To move from 2/2/2 to 3/3/5, submit an EKS scaling update with `minSize=2,maxSize=5,desiredSize=3`. Wait for that update to succeed, then apply the Terraform inputs with the new minimum of three. [Update a managed node group](https://docs.aws.amazon.com/eks/latest/userguide/update-managed-node-group.html)

The sandbox uses a local state file per root. Terraform locks those files locally. For shared environments, use a versioned, encrypted S3 bucket with public access blocked and IAM limited to each environment's state and lock objects. Uncomment the S3 backend in each root and create two backend config files with `bucket`, `region`, and different `key` values such as `production/cluster.tfstate` and `production/platform.tfstate`. The backend blocks enable native S3 locking. Export `CLUSTER_BACKEND_CONFIG` and `PLATFORM_BACKEND_CONFIG` with the absolute paths to those files before using `make`. Initialization stops if Terraform reports that it ignored a supplied backend config. For an existing local deployment, back up the state and run `terraform init -migrate-state -backend-config=...` in each root first. Use a distinct cluster name, account configuration, and state keys for each environment. [Terraform local backend](https://developer.hashicorp.com/terraform/language/backend/local) · [Terraform S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3)

For Kubernetes upgrades, review `system_ami_release_version` and `eks_addon_versions` alongside `kubernetes_version`. Check the managed group release and add-on builds in the target Region, then check both Karpenter charts and the separate `karpenter_ami_alias`. Rehearse upgrades in a sandbox. [EKS add-on versions](https://docs.aws.amazon.com/eks/latest/userguide/addon-compat.html) · [Karpenter compatibility](https://karpenter.sh/docs/upgrading/compatibility/)

When migrating a live cluster from node-role CNI permissions, keep those permissions during the first rollout. Verify the Pod Identity agent, `aws-node` and networking on a fresh node before removing the CNI policy from both node roles. Check existing workload tolerations before tainting the system group. [AWS VPC CNI permissions](https://docs.aws.amazon.com/eks/latest/userguide/cni-iam-role.html)

GitOps can later reconcile the Karpenter charts and NodePools. Transfer ownership of each release before enabling reconciliation. Run `make check` as a pull request gate when adding CI, and use your organization's policy scanner and deployment role.

For CI deployment, initialize with `make init-cluster` and `make init-platform`. Run `terraform plan -input=false -out=...` with the environment's inputs, review the plan, and run `terraform apply -input=false <saved-plan>` on that exact file. Complete the cluster apply before planning the platform. Keep plan artifacts private because they can contain sensitive values. [Running Terraform in automation](https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform)
