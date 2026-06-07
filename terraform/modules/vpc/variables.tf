variable "project" {
  description = "Project name used as a prefix for all resources"
  type        = string
}

variable "environment" {
  description = "Deployment environment (dev / staging / prod)"
  type        = string
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod"
  }
}

variable "aws_region" {
  description = "AWS region for this VPC"
  type        = string
}

variable "region_short" {
  description = "Short alias for the region (e.g. use1, aps1, euw1)"
  type        = string
}

variable "vpc_cidr" {
  description = "Primary CIDR block for the VPC (e.g. 10.0.0.0/16)"
  type        = string
}

variable "availability_zones" {
  description = "List of AZs to create subnets in (must be 2 or 3)"
  type        = list(string)
  validation {
    condition     = length(var.availability_zones) >= 2 && length(var.availability_zones) <= 3
    error_message = "Provide between 2 and 3 availability zones."
  }
}

variable "transit_gateway_id" {
  description = "ID of the Transit Gateway to attach to (null = no TGW attachment)"
  type        = string
  default     = null
}

variable "tgw_destination_cidr" {
  description = "Remote CIDR block routed via the Transit Gateway (e.g. the other region's VPC CIDR)"
  type        = string
  default     = "10.0.0.0/8"
}

variable "tags" {
  description = "Additional tags to merge onto all resources"
  type        = map(string)
  default     = {}
}
