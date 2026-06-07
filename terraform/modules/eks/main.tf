###############################################################################
# EventsPlatform – Reusable EKS Cluster Module
# Features:
#   - Private API server endpoint
#   - IRSA (IAM Roles for Service Accounts) via OIDC
#   - Mixed On-Demand + Spot node groups with clear eviction strategy
#   - Cluster add-ons managed via Terraform (VPC CNI, CoreDNS, kube-proxy, EBS CSI)
#   - KMS encryption for secrets at rest
###############################################################################

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
  required_version = ">= 1.5.0"
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  name = "${var.project}-${var.environment}-${var.region_short}"
  tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

###############################################################################
# KMS Key – Encrypt EKS secrets at rest
###############################################################################
resource "aws_kms_key" "eks" {
  description             = "KMS key for ${local.name} EKS cluster secrets"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = merge(local.tags, { Name = "${local.name}-eks-kms" })
}

resource "aws_kms_alias" "eks" {
  name          = "alias/${local.name}-eks"
  target_key_id = aws_kms_key.eks.key_id
}

###############################################################################
# IAM Role – EKS Control Plane
###############################################################################
data "aws_iam_policy_document" "eks_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_cluster" {
  name               = "${local.name}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.eks_assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

###############################################################################
# Security Group – Control Plane
###############################################################################
resource "aws_security_group" "cluster" {
  name        = "${local.name}-eks-cluster-sg"
  description = "EKS cluster control plane security group"
  vpc_id      = var.vpc_id

  # Allow HTTPS from within the VPC (kubectl, webhooks)
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
    description = "HTTPS from VPC"
  }

  # Allow all egress (required for control plane ↔ node communication)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "All egress"
  }

  tags = merge(local.tags, { Name = "${local.name}-eks-cluster-sg" })
}

###############################################################################
# EKS Cluster
###############################################################################
resource "aws_eks_cluster" "this" {
  name     = local.name
  role_arn = aws_iam_role.eks_cluster.arn
  version  = var.kubernetes_version

  vpc_config {
    subnet_ids              = concat(var.private_subnet_ids, var.public_subnet_ids)
    security_group_ids      = [aws_security_group.cluster.id]
    endpoint_private_access = true   # REQUIRED: all API calls stay within VPC
    endpoint_public_access  = false  # No public API endpoint
  }

  # Encrypt Kubernetes secrets at rest with KMS
  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = aws_kms_key.eks.arn
    }
  }

  # Enable relevant control-plane log types
  enabled_cluster_log_types = [
    "api", "audit", "authenticator", "controllerManager", "scheduler"
  ]

  # IRSA requires the OIDC issuer to be enabled
  # (automatically enabled on EKS ≥ 1.13)

  depends_on = [aws_iam_role_policy_attachment.eks_cluster_policy]
  tags       = local.tags
}

###############################################################################
# OIDC Provider – IRSA (IAM Roles for Service Accounts)
###############################################################################
data "tls_certificate" "oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "this" {
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.oidc.certificates[0].sha1_fingerprint]
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  tags            = local.tags
}

###############################################################################
# Helper: IRSA assume-role policy generator (exposed as output)
###############################################################################
data "aws_iam_policy_document" "irsa_assume" {
  for_each = var.irsa_roles

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.this.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(aws_iam_openid_connect_provider.this.url, "https://", "")}:sub"
      values   = ["system:serviceaccount:${each.value.namespace}:${each.value.service_account}"]
    }
  }
}

resource "aws_iam_role" "irsa" {
  for_each           = var.irsa_roles
  name               = "${local.name}-irsa-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.irsa_assume[each.key].json
  tags               = local.tags
}

###############################################################################
# Node Groups
###############################################################################

# --- IAM Role for worker nodes ---
data "aws_iam_policy_document" "node_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.name}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "node_policies" {
  for_each = toset([
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# --- Security Group – Nodes ---
resource "aws_security_group" "nodes" {
  name        = "${local.name}-eks-nodes-sg"
  description = "EKS worker node security group"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Node to node (all protocols)"
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    self            = true
  }

  ingress {
    description              = "Control plane to nodes"
    from_port                = 1025
    to_port                  = 65535
    protocol                 = "tcp"
    security_groups          = [aws_security_group.cluster.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "All egress"
  }

  tags = merge(local.tags, {
    Name                                        = "${local.name}-eks-nodes-sg"
    "kubernetes.io/cluster/${local.name}"       = "owned"
  })
}

# --- On-Demand Node Group (critical system workloads) ---
resource "aws_eks_node_group" "on_demand" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${local.name}-on-demand"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.private_subnet_ids

  # Use On-Demand for control-plane addons and latency-sensitive workloads
  capacity_type = "ON_DEMAND"

  # Mixed instance types via launch template
  launch_template {
    id      = aws_launch_template.nodes.id
    version = aws_launch_template.nodes.latest_version
  }

  instance_types = var.on_demand_instance_types # e.g. ["m6i.xlarge", "m6a.xlarge"]

  scaling_config {
    desired_size = var.on_demand_desired
    min_size     = var.on_demand_min
    max_size     = var.on_demand_max
  }

  update_config {
    max_unavailable_percentage = 25
  }

  # Prevent pods with no toleration from scheduling here
  taint {
    key    = "workload-type"
    value  = "system"
    effect = "NO_SCHEDULE"
  }

  labels = {
    "eventsplatform.com/node-pool"     = "on-demand"
    "eventsplatform.com/workload-type" = "system"
  }

  depends_on = [aws_iam_role_policy_attachment.node_policies]
  tags       = local.tags

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}

# --- Spot Node Group (stateless batch / campaign-burst workloads) ---
resource "aws_eks_node_group" "spot" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${local.name}-spot"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.private_subnet_ids

  capacity_type  = "SPOT"
  instance_types = var.spot_instance_types # Diversify: m5, m6i, m6a, c5, c6i

  launch_template {
    id      = aws_launch_template.nodes.id
    version = aws_launch_template.nodes.latest_version
  }

  scaling_config {
    desired_size = var.spot_desired
    min_size     = var.spot_min
    max_size     = var.spot_max
  }

  update_config {
    max_unavailable_percentage = 33
  }

  labels = {
    "eventsplatform.com/node-pool"     = "spot"
    "eventsplatform.com/workload-type" = "batch"
  }

  # Spot nodes are labelled so only tolerant workloads land here
  # Cluster Autoscaler respects these labels during scale-out decisions

  depends_on = [aws_iam_role_policy_attachment.node_policies]
  tags       = local.tags

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}

# --- Launch Template (shared) ---
resource "aws_launch_template" "nodes" {
  name_prefix            = "${local.name}-node-"
  update_default_version = true

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 50
      volume_type           = "gp3"
      iops                  = 3000
      throughput            = 125
      delete_on_termination = true
      encrypted             = true
      kms_key_id            = aws_kms_key.eks.arn
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 enforced
    http_put_response_hop_limit = 1
  }

  monitoring { enabled = true }

  vpc_security_group_ids = [aws_security_group.nodes.id]

  # Node termination handler SIGTERM hook for Spot
  instance_initiated_shutdown_behavior = "terminate"

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${local.name}-node" })
  }

  user_data = base64encode(templatefile("${path.module}/templates/userdata.sh.tpl", {
    cluster_name = aws_eks_cluster.this.name
    region       = data.aws_region.current.name
  }))

  tags = local.tags
}

###############################################################################
# Cluster Add-ons (managed by Terraform, not Helm)
###############################################################################
locals {
  addons = {
    "vpc-cni" = {
      version               = var.addon_versions.vpc_cni
      resolve_conflicts     = "OVERWRITE"
      service_account_role  = aws_iam_role.irsa["vpc-cni"].arn
    }
    "coredns" = {
      version               = var.addon_versions.coredns
      resolve_conflicts     = "OVERWRITE"
      service_account_role  = null
    }
    "kube-proxy" = {
      version               = var.addon_versions.kube_proxy
      resolve_conflicts     = "OVERWRITE"
      service_account_role  = null
    }
    "aws-ebs-csi-driver" = {
      version               = var.addon_versions.ebs_csi
      resolve_conflicts     = "OVERWRITE"
      service_account_role  = aws_iam_role.irsa["ebs-csi"].arn
    }
  }
}

resource "aws_eks_addon" "this" {
  for_each = local.addons

  cluster_name             = aws_eks_cluster.this.name
  addon_name               = each.key
  addon_version            = each.value.version
  resolve_conflicts_on_create = each.value.resolve_conflicts
  resolve_conflicts_on_update = each.value.resolve_conflicts
  service_account_role_arn    = each.value.service_account_role

  tags = local.tags

  depends_on = [
    aws_eks_node_group.on_demand,
    aws_eks_node_group.spot
  ]
}
