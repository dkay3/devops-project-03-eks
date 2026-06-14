# Project 3 — Complete Deployment Guide v2
## Everything we built, every fix, every gotcha, and how Projects 2 and 3 connect

---

## CRITICAL — Read this first: Why Project 2 needs Project 3's VPC

When you destroy and redeploy Project 3, a **brand new VPC is created** with
a new VPC ID and new subnet IDs. Project 2's Terraform stores the old VPC ID
in its tfvars file. When you then try to deploy Project 2's ECS infrastructure
(ALB, security groups, target groups) into the old VPC ID, AWS rejects it
because that VPC no longer exists.

**The rule:** Every time you redeploy Project 3 from scratch, you MUST update
Project 2's terraform.tfvars with the new VPC ID and subnet IDs from Project 3
BEFORE running Project 2's terraform apply.

**Why they share a VPC:**
Project 2's ECS service and Project 3's EKS cluster both live in the same AWS
region. Rather than paying for two VPCs, Project 2's ALB and ECS tasks are
deployed into Project 3's VPC. This is also how it works in real companies —
multiple services share a VPC and communicate privately.

```
Project 3 VPC (10.1.0.0/16)
├── Public subnets  → ALB lives here (both Project 2 ECS and Project 3 EKS)
├── Private subnets → ECS tasks live here (Project 2)
└── Private subnets → EKS nodes live here (Project 3)
```

---

## How Projects 2 and 3 connect end to end

```
Developer pushes code
        │
        ▼
GitHub Actions (Project 2)
        │
        ├── Runs pytest tests
        ├── Builds Docker image
        ├── Pushes to AWS ECR ←─────────────────────────────────┐
        └── Deploys to ECS (Project 2 path)                     │
                                                                 │
EKS cluster (Project 3) ────────────────── pulls image from ECR─┘
        │
        ├── Helm chart pulls image from ECR
        ├── Runs 2 replicas with HPA
        └── Serves traffic via ALB ingress
```

**The ECR repository is the bridge between the two projects.**
ECR URL: `377943217287.dkr.ecr.us-east-1.amazonaws.com/devops-p02-app`

---

## Complete list of every change and fix we made

### Infrastructure changes

**terraform/versions.tf**
- REMOVED: helm and kubernetes providers entirely
- REASON: Terraform's Helm provider times out authenticating to EKS
- RULE: Never install Helm releases inside Terraform for EKS

**terraform/variables.tf + terraform.tfvars**
- CHANGED: kubernetes_version from "1.29" to "1.32"
- REASON: 1.29 is end of life and AWS rejects new node groups on it

**terraform/modules/eks/main.tf**
- ADDED: `ami_type = "AL2023_x86_64_STANDARD"` to node group
- REASON: Required for Kubernetes 1.32 — older AMI not supported

**terraform/modules/irsa/main.tf**
- ADDED: Full cluster_autoscaler IAM role and policy
- REASON: Was missing from original file, outputs.tf referenced it

**terraform/modules/irsa/lb-controller-policy.json (or inline)**
- USED inline jsonencode instead of file reference
- REASON: File path resolution fails on Windows paths in WSL2

**terraform/main.tf**
- REMOVED: helm_release.aws_lb_controller block
- REMOVED: helm_release.cluster_autoscaler block
- REASON: Both caused context deadline exceeded errors in Terraform

### Terraform state fixes

```bash
# Removed orphaned helm_release entries from state
terraform state rm helm_release.aws_lb_controller
terraform state rm helm_release.cluster_autoscaler
```

### IAM fixes

**LB Controller role — missing v3.x permission**
- ADDED: inline policy `lb-controller-extra-permissions`
- MISSING ACTION: `elasticloadbalancing:DescribeListenerAttributes`
- REASON: AWS LB Controller v3.x added new API calls not in v2.x policy
- FIX: Must run this after EVERY fresh cluster deployment:

```bash
aws iam put-role-policy \
  --role-name devops-p03-dev-lb-controller-role \
  --policy-name lb-controller-extra-permissions \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Action": [
        "elasticloadbalancing:DescribeListenerAttributes",
        "elasticloadbalancing:ModifyListenerAttributes",
        "elasticloadbalancing:DescribeListenerCertificates",
        "elasticloadbalancing:DescribeRules",
        "elasticloadbalancing:DescribeSSLPolicies",
        "elasticloadbalancing:DescribeTrustStores",
        "elasticloadbalancing:DescribeTargetGroupAttributes",
        "elasticloadbalancing:DescribeLoadBalancerAttributes"
      ],
      "Resource": "*"
    }]
  }'
```

**EKS Node role — missing ECR permission**
- ADDED: AmazonEC2ContainerRegistryReadOnly to node role
- REASON: Nodes couldn't pull Docker image from ECR
- FIX: Must run this after EVERY fresh cluster deployment:

```bash
aws iam attach-role-policy \
  --role-name devops-p03-dev-eks-node-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly
```

### Helm install fixes

**AWS Load Balancer Controller**
- ADDED: `--set vpcId=$VPC_ID` — must be explicit, subcommand fails silently
- ADDED: `--set region=us-east-1`
- REASON: Without VPC ID the controller cannot provision ALBs

**Cluster Autoscaler**
- ADDED: `--set rbac.serviceAccount.name=cluster-autoscaler`
- REASON: Helm default SA name is `cluster-autoscaler-aws-cluster-autoscaler`
  but IRSA trust policy expects `cluster-autoscaler` — mismatch causes
  AccessDenied on sts:AssumeRoleWithWebIdentity

**LB Controller restart after IAM change**
- Required: `kubectl rollout restart deployment aws-load-balancer-controller -n kube-system`
- REASON: Pods must restart to pick up new IAM permissions

---

## SMART DEPLOYMENT — Complete order for fresh deployment

### PRE-FLIGHT — Verify tools

```bash
# Open WSL2 Ubuntu terminal (not Windows PowerShell)
terraform -version    # need 1.6+
aws --version         # need 2.x
kubectl version --client
helm version
aws sts get-caller-identity  # confirms credentials work
```

---

### STAGE 1 — Deploy Project 3 infrastructure

```bash
cd "/mnt/c/Users/THINKPAD/OneDrive/Documents/Devops/DevOps Capstone Project/project-03-eks/terraform"

terraform init
terraform apply -auto-approve
# Takes 12-15 minutes
```

---

### STAGE 2 — Get new VPC and subnet IDs (CRITICAL STEP)

Run this immediately after terraform apply completes:

```bash
# Get new VPC ID
VPC_ID=$(aws eks describe-cluster \
  --name devops-p03-dev-cluster \
  --region us-east-1 \
  --query 'cluster.resourcesVpcConfig.vpcId' \
  --output text)

echo "================================================"
echo "NEW VPC ID: $VPC_ID"
echo "================================================"

# Get public subnet IDs
echo "PUBLIC SUBNETS:"
aws ec2 describe-subnets \
  --filters \
    "Name=vpc-id,Values=$VPC_ID" \
    "Name=tag:Name,Values=*public*" \
  --query 'Subnets[*].SubnetId' \
  --output text
```

---

### STAGE 3 — Update Project 2 tfvars with new VPC (CRITICAL STEP)

Open this file:
```
/mnt/c/Users/THINKPAD/OneDrive/Documents/Devops/DevOps Capstone Project/Project 2/terraform/terraform.tfvars
```

Update with the values from Stage 2:

```hcl
aws_region        = "us-east-1"
environment       = "dev"
project_name      = "devops-p02"
vpc_id            = "vpc-XXXXXXXXX"           # ← paste NEW VPC ID here
public_subnet_ids = ["subnet-XXX", "subnet-YYY"]  # ← paste NEW subnet IDs here
```

WHY: Project 2's ALB and ECS tasks deploy into this VPC.
If this is wrong, terraform apply on Project 2 will fail with
InvalidVpcID.NotFound.

---

### STAGE 4 — Configure kubectl

```bash
aws eks update-kubeconfig \
  --region us-east-1 \
  --name devops-p03-dev-cluster

# Verify nodes are ready before continuing
kubectl get nodes
# Must show 2 nodes in Ready state
```

---

### STAGE 5 — Add Helm repos

```bash
helm repo add eks https://aws.github.io/eks-charts
helm repo add autoscaler https://kubernetes.github.io/autoscaler
helm repo update
```

---

### STAGE 6 — Get IAM role ARNs

```bash
LB_ROLE_ARN=$(aws iam get-role \
  --role-name devops-p03-dev-lb-controller-role \
  --query 'Role.Arn' --output text)

AUTOSCALER_ROLE_ARN=$(aws iam get-role \
  --role-name devops-p03-dev-autoscaler-role \
  --query 'Role.Arn' --output text)

echo "LB Role:         $LB_ROLE_ARN"
echo "Autoscaler Role: $AUTOSCALER_ROLE_ARN"
echo "VPC ID:          $VPC_ID"
```

---

### STAGE 7 — Install AWS Load Balancer Controller

```bash
helm install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=devops-p03-dev-cluster \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$LB_ROLE_ARN" \
  --set region=us-east-1 \
  --set vpcId=$VPC_ID

# Verify — wait 30 seconds first
sleep 30
kubectl get pods -n kube-system | grep aws-load-balancer
# Need: 2/2 Running
```

---

### STAGE 8 — Add missing LB Controller IAM permission

DO THIS EVERY TIME — required for v3.x:

```bash
aws iam put-role-policy \
  --role-name devops-p03-dev-lb-controller-role \
  --policy-name lb-controller-extra-permissions \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Action": [
        "elasticloadbalancing:DescribeListenerAttributes",
        "elasticloadbalancing:ModifyListenerAttributes",
        "elasticloadbalancing:DescribeListenerCertificates",
        "elasticloadbalancing:DescribeRules",
        "elasticloadbalancing:DescribeSSLPolicies",
        "elasticloadbalancing:DescribeTrustStores",
        "elasticloadbalancing:DescribeTargetGroupAttributes",
        "elasticloadbalancing:DescribeLoadBalancerAttributes"
      ],
      "Resource": "*"
    }]
  }'

# Restart controller to pick up new permissions
kubectl rollout restart deployment \
  aws-load-balancer-controller -n kube-system

sleep 20
kubectl get pods -n kube-system | grep aws-load-balancer
# Need: 2/2 Running
```

---

### STAGE 9 — Install Cluster Autoscaler

```bash
helm install cluster-autoscaler autoscaler/cluster-autoscaler \
  -n kube-system \
  --set autoDiscovery.clusterName=devops-p03-dev-cluster \
  --set awsRegion=us-east-1 \
  --set rbac.serviceAccount.name=cluster-autoscaler \
  --set "rbac.serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$AUTOSCALER_ROLE_ARN"

sleep 30
kubectl get pods -n kube-system | grep cluster-autoscaler
# Need: 1/1 Running
```

---

### STAGE 10 — Fix ECR pull permissions on nodes

DO THIS EVERY TIME:

```bash
aws iam attach-role-policy \
  --role-name devops-p03-dev-eks-node-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly
```

---

### STAGE 11 — Make sure ECR image exists

```bash
aws ecr list-images \
  --repository-name devops-p02-app \
  --region us-east-1 \
  --query 'imageIds[*].imageTag' \
  --output table
```

If table is empty — trigger Project 2 pipeline:

```bash
cd "/mnt/c/Users/THINKPAD/OneDrive/Documents/Devops/DevOps Capstone Project/Project 2"
git commit --allow-empty -m "ci: push image to ECR"
git push
# Wait for GitHub Actions to complete then re-run the list-images check
```

---

### STAGE 12 — Deploy the app with Helm

```bash
cd "/mnt/c/Users/THINKPAD/OneDrive/Documents/Devops/DevOps Capstone Project/project-03-eks"

# If first time deploying:
helm install devops-app ./helm/devops-app \
  --namespace default \
  --set image.repository=377943217287.dkr.ecr.us-east-1.amazonaws.com/devops-p02-app \
  --set image.tag=latest \
  --set env.AUTHOR_NAME="Dyke C Kangoma"

# If already installed from previous session:
helm upgrade devops-app ./helm/devops-app \
  --namespace default \
  --set image.repository=377943217287.dkr.ecr.us-east-1.amazonaws.com/devops-p02-app \
  --set image.tag=latest \
  --set env.AUTHOR_NAME="Dyke C Kangoma"

# Watch pods — wait for 1/1 Running
kubectl get pods -w
# Ctrl+C when both pods show Running
```

---

### STAGE 13 — Get the live URL

```bash
kubectl get ingress
# Watch ADDRESS column — takes 2-3 minutes to populate

# If ADDRESS is still empty after 3 minutes:
kubectl rollout restart deployment \
  aws-load-balancer-controller -n kube-system
kubectl get ingress
```

---

### STAGE 14 — Full health check

```bash
echo "=== NODES ===" && kubectl get nodes
echo "=== PODS ===" && kubectl get pods
echo "=== INGRESS ===" && kubectl get ingress
echo "=== HPA ===" && kubectl get hpa
echo "=== CONTROLLERS ===" && \
  kubectl get pods -n kube-system | \
  grep -E "aws-load-balancer|cluster-autoscaler"

# Test the app
ALB_URL=$(kubectl get ingress devops-app \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s http://$ALB_URL/health
```

---

## TEAR DOWN — Run in this exact order

```bash
# Step 1 — Remove Helm releases (this deletes the ALB from AWS)
helm uninstall devops-app 2>/dev/null
helm uninstall aws-load-balancer-controller -n kube-system 2>/dev/null
helm uninstall cluster-autoscaler -n kube-system 2>/dev/null

# Step 2 — Wait for ALB to be fully deleted before destroying VPC
echo "Waiting 2 minutes for ALB cleanup..."
sleep 120

# Step 3 — Destroy all infrastructure
cd "/mnt/c/Users/THINKPAD/OneDrive/Documents/Devops/DevOps Capstone Project/project-03-eks/terraform"
terraform destroy -auto-approve
```

WARNING: If you skip Step 1 and run terraform destroy directly,
the ALB stays alive in AWS because Kubernetes created it — not Terraform.
This leaves orphaned resources you have to delete manually in the console.

---

## Quick reference — key values

| Item | Value |
|---|---|
| Cluster name | devops-p03-dev-cluster |
| Region | us-east-1 |
| Kubernetes version | 1.32 |
| Node instance type | t3.medium |
| Node IAM role | devops-p03-dev-eks-node-role |
| LB controller role | devops-p03-dev-lb-controller-role |
| Autoscaler role | devops-p03-dev-autoscaler-role |
| ECR image | 377943217287.dkr.ecr.us-east-1.amazonaws.com/devops-p02-app |
| Terraform state bucket | yourname-terraform-state-2024 |
| Terraform state key | project-03/terraform.tfstate |
| Project 2 tfvars path | Project 2/terraform/terraform.tfvars |

## Things that must happen after EVERY fresh terraform apply

1. Update Project 2 terraform.tfvars with new VPC ID and subnet IDs
2. Add lb-controller-extra-permissions IAM policy to LB controller role
3. Attach AmazonEC2ContainerRegistryReadOnly to node role
4. Restart LB controller after IAM policy is added
5. Use `helm upgrade` instead of `helm install` if app was deployed before

