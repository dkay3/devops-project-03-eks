# Project 03 — Kubernetes on EKS with Terraform

Production-grade Kubernetes cluster on AWS EKS, provisioned entirely
with Terraform. Microservices deployed via Helm charts with auto-scaling,
ALB ingress, and GitOps-ready ArgoCD configuration.

## Live demo

App running at:
```
http://k8s-default-devopsap-dad0ceb4ee-1976066999.us-east-1.elb.amazonaws.com
```

## Architecture

```
Internet
    │
    ▼
AWS ALB (internet-facing)
    │
    ▼
┌─────────────────────────────────────────────┐
│  EKS Cluster — devops-p03-dev-cluster       │
│  Kubernetes 1.32 · AL2023 nodes             │
│                                             │
│  ┌─────────────┐  ┌─────────────────────┐  │
│  │ App pods    │  │ kube-system         │  │
│  │ 2 replicas  │  │ ALB Controller      │  │
│  │ HPA enabled │  │ Cluster Autoscaler  │  │
│  └─────────────┘  └─────────────────────┘  │
│                                             │
│  Private subnets — nodes live here          │
│  Public subnets  — ALB lives here           │
└─────────────────────────────────────────────┘
    │
    ▼
AWS ECR — Docker image source (from Project 02)
    │
    ▼
Terraform remote state — S3 + DynamoDB lock
```

## What this provisions

| Resource | Details |
|---|---|
| VPC | 10.1.0.0/16 · public + private subnets across 2 AZs |
| EKS cluster | Kubernetes 1.32 · AL2023 managed node groups |
| Nodes | 2x t3.medium · min 1 · max 3 · Cluster Autoscaler |
| ALB ingress | AWS Load Balancer Controller v3.x · internet-facing |
| IRSA | IAM roles for service accounts via OIDC |
| Helm | App deployed as versioned Helm chart |
| HPA | Auto-scales pods on CPU > 70% |
| Remote state | S3 backend + DynamoDB lock |

## How Project 02 connects to this

Project 02 builds and pushes a Docker image to AWS ECR via GitHub Actions.
This project pulls that same image from ECR and runs it on Kubernetes.

```
Project 02 → GitHub Actions → Docker → ECR
                                         ↓
Project 03 → Terraform → EKS → Helm → pulls from ECR → live on K8s
```

## Prerequisites

- AWS account with programmatic access
- Terraform >= 1.6.0
- kubectl
- Helm >= 3.0
- AWS CLI >= 2.x
- Project 02 deployed (ECR image must exist)

## Quick start

### 1. Deploy infrastructure

```bash
cd terraform
terraform init
terraform apply
```

### 2. Configure kubectl

```bash
aws eks update-kubeconfig \
  --region us-east-1 \
  --name devops-p03-dev-cluster
```

### 3. Add Helm repos

```bash
helm repo add eks https://aws.github.io/eks-charts
helm repo add autoscaler https://kubernetes.github.io/autoscaler
helm repo update
```

### 4. Get values

```bash
VPC_ID=$(aws eks describe-cluster \
  --name devops-p03-dev-cluster \
  --region us-east-1 \
  --query 'cluster.resourcesVpcConfig.vpcId' \
  --output text)

LB_ROLE_ARN=$(aws iam get-role \
  --role-name devops-p03-dev-lb-controller-role \
  --query 'Role.Arn' --output text)

AUTOSCALER_ROLE_ARN=$(aws iam get-role \
  --role-name devops-p03-dev-autoscaler-role \
  --query 'Role.Arn' --output text)
```

### 5. Install AWS Load Balancer Controller

```bash
helm install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=devops-p03-dev-cluster \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$LB_ROLE_ARN" \
  --set region=us-east-1 \
  --set vpcId=$VPC_ID

# Add missing v3.x IAM permission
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

### 6. Install Cluster Autoscaler

```bash
helm install cluster-autoscaler autoscaler/cluster-autoscaler \
  -n kube-system \
  --set autoDiscovery.clusterName=devops-p03-dev-cluster \
  --set awsRegion=us-east-1 \
  --set rbac.serviceAccount.name=cluster-autoscaler \
  --set "rbac.serviceAccount.annotations.eks\.amazonaws\.com/role-arn=$AUTOSCALER_ROLE_ARN"
```

### 7. Deploy the app

```bash
helm install devops-app ./helm/devops-app \
  --namespace default \
  --set image.repository=YOUR_ECR_URL/devops-p02-app \
  --set image.tag=latest \
  --set env.AUTHOR_NAME="Your Name"
```

### 8. Get the URL

```bash
kubectl get ingress
# Copy the ADDRESS value and open in browser
```

## Tear down

```bash
# Always uninstall Helm releases before terraform destroy
helm uninstall devops-app
helm uninstall aws-load-balancer-controller -n kube-system
helm uninstall cluster-autoscaler -n kube-system
sleep 120
cd terraform && terraform destroy
```

## Key lessons learned

- Never install Helm releases inside Terraform for EKS — always install
  manually after the cluster is up
- AWS LB Controller v3.x requires `DescribeListenerAttributes` permission
  not included in the v2.x IAM policy
- Cluster Autoscaler service account name must match the IRSA trust policy
  exactly — use `--set rbac.serviceAccount.name=cluster-autoscaler`
- Always destroy Helm releases before Terraform or you get stuck ALBs

## Part of the DevOps Portfolio Series

| Project | Description |
|---|---|
| Project 01 | Terraform AWS Infrastructure |
| Project 02 | CI/CD Pipeline with GitHub Actions |
| **Project 03** ← you are here | Kubernetes on EKS |
| Project 04 | Prometheus + Grafana Observability Stack |
| Project 05 | DevSecOps Pipeline |
| Project 06 | Capstone — End-to-End Production Platform |

---
Built on WSL2 · Terraform 1.x · Kubernetes 1.32 · Helm · AWS EKS