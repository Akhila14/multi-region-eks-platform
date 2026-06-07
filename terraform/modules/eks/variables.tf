variable "project" {
  type        = string
  description = "Project name prefix"
}

variable "environment" {
  type        = string
  description = "Environment: dev | staging | prod"
}

variable "region_short" {
  type        = string
  description = "Short region code, e.g. use1, aps1"
}

variable "kubernetes_version" {
  type        = string
  description = "EKS Kubernetes version, e.g. 1.30"
  default     = "1.30"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the cluster is placed"
}

variable "vpc_cidr" {
  type        = string
  description = "VPC CIDR (used for security group ingress rules)"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for EKS nodes and control plane ENIs"
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "Public subnet IDs (listed in cluster VPC config for ALB discovery)"
}

variable "on_demand_instance_types" {
  type        = list(string)
  description = "Instance types for the On-Demand node group"
  default     = ["m6i.xlarge", "m6a.xlarge", "m5.xlarge"]
}

variable "on_demand_desired" { type = number; default = 3 }
variable "on_demand_min"     { type = number; default = 2 }
variable "on_demand_max"     { type = number; default = 10 }

variable "spot_instance_types" {
  type        = list(string)
  description = "Instance type pool for Spot node group (diversify to reduce interruption risk)"
  default     = ["m6i.2xlarge", "m6a.2xlarge", "m5.2xlarge", "c6i.2xlarge", "c5.2xlarge"]
}

variable "spot_desired" { type = number; default = 5 }
variable "spot_min"     { type = number; default = 0 }
variable "spot_max"     { type = number; default = 50 }

variable "addon_versions" {
  description = "Pinned versions for each managed add-on"
  type = object({
    vpc_cni   = string
    coredns   = string
    kube_proxy = string
    ebs_csi   = string
  })
  default = {
    vpc_cni    = "v1.18.0-eksbuild.1"
    coredns    = "v1.11.1-eksbuild.4"
    kube_proxy = "v1.30.0-eksbuild.3"
    ebs_csi    = "v1.30.0-eksbuild.1"
  }
}

variable "irsa_roles" {
  description = "Map of IRSA role configs: key → { namespace, service_account }"
  type = map(object({
    namespace       = string
    service_account = string
  }))
  default = {
    "vpc-cni" = {
      namespace       = "kube-system"
      service_account = "aws-node"
    }
    "ebs-csi" = {
      namespace       = "kube-system"
      service_account = "ebs-csi-controller-sa"
    }
    "cluster-autoscaler" = {
      namespace       = "kube-system"
      service_account = "cluster-autoscaler"
    }
    "external-secrets" = {
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
    "load-balancer-controller" = {
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
