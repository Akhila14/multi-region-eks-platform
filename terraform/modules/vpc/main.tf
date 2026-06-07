###############################################################################
# EventsPlatform – Reusable Multi-Region VPC Module
# Supports: public / private / intra (database) subnets, Transit Gateway,
#           VPC Flow Logs → S3 with lifecycle policies.
###############################################################################

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  required_version = ">= 1.5.0"
}

###############################################################################
# Local helpers
###############################################################################
locals {
  name   = "${var.project}-${var.environment}-${var.region_short}"
  tags   = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    Region      = var.aws_region
  })

  # Derive subnet CIDRs automatically from the VPC CIDR
  # Layout: first /4 of space → public, second → private, third → intra
  az_count         = length(var.availability_zones)
  public_subnets   = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 4, i)]
  private_subnets  = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 4, i + 4)]
  intra_subnets    = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 4, i + 8)]
}

###############################################################################
# VPC
###############################################################################
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags, { Name = local.name })
}

###############################################################################
# Internet Gateway (public subnets only)
###############################################################################
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${local.name}-igw" })
}

###############################################################################
# Public Subnets
###############################################################################
resource "aws_subnet" "public" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.public_subnets[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = merge(local.tags, {
    Name                     = "${local.name}-public-${var.availability_zones[count.index]}"
    "kubernetes.io/role/elb" = "1"   # Required for AWS Load Balancer Controller
    Tier                     = "public"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${local.name}-public-rt" })
}

resource "aws_route" "public_igw" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count          = local.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

###############################################################################
# NAT Gateways (one per AZ for HA)
###############################################################################
resource "aws_eip" "nat" {
  count  = local.az_count
  domain = "vpc"
  tags   = merge(local.tags, { Name = "${local.name}-nat-eip-${count.index}" })
}

resource "aws_nat_gateway" "this" {
  count         = local.az_count
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id
  tags          = merge(local.tags, { Name = "${local.name}-nat-${count.index}" })

  depends_on = [aws_internet_gateway.this]
}

###############################################################################
# Private Subnets (workload / EKS node subnets)
###############################################################################
resource "aws_subnet" "private" {
  count             = local.az_count
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.private_subnets[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = merge(local.tags, {
    Name                              = "${local.name}-private-${var.availability_zones[count.index]}"
    "kubernetes.io/role/internal-elb" = "1"
    Tier                              = "private"
  })
}

resource "aws_route_table" "private" {
  count  = local.az_count
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${local.name}-private-rt-${count.index}" })
}

resource "aws_route" "private_nat" {
  count                  = local.az_count
  route_table_id         = aws_route_table.private[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[count.index].id
}

resource "aws_route_table_association" "private" {
  count          = local.az_count
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

###############################################################################
# Intra (Database) Subnets – no Internet, no NAT
###############################################################################
resource "aws_subnet" "intra" {
  count             = local.az_count
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.intra_subnets[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = merge(local.tags, {
    Name = "${local.name}-intra-${var.availability_zones[count.index]}"
    Tier = "intra"
  })
}

resource "aws_route_table" "intra" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${local.name}-intra-rt" })
  # No routes — completely isolated
}

resource "aws_route_table_association" "intra" {
  count          = local.az_count
  subnet_id      = aws_subnet.intra[count.index].id
  route_table_id = aws_route_table.intra.id
}

###############################################################################
# Transit Gateway Attachment
# We use TGW instead of VPC Peering:
#   - Peering is N*(N-1)/2 connections — does not scale past 3-4 VPCs
#   - TGW is hub-and-spoke; single attachment point per VPC
#   - TGW supports centralized routing, inspection, and future SD-WAN integration
###############################################################################
resource "aws_ec2_transit_gateway_vpc_attachment" "this" {
  count              = var.transit_gateway_id != null ? 1 : 0
  transit_gateway_id = var.transit_gateway_id
  vpc_id             = aws_vpc.this.id
  subnet_ids         = aws_subnet.private[*].id

  dns_support                                     = "enable"
  transit_gateway_default_route_table_association = true
  transit_gateway_default_route_table_propagation = true

  tags = merge(local.tags, { Name = "${local.name}-tgw-attach" })
}

# Route to TGW for inter-region CIDR blocks
resource "aws_route" "private_tgw" {
  count                  = var.transit_gateway_id != null ? local.az_count : 0
  route_table_id         = aws_route_table.private[count.index].id
  destination_cidr_block = var.tgw_destination_cidr
  transit_gateway_id     = var.transit_gateway_id

  depends_on = [aws_ec2_transit_gateway_vpc_attachment.this]
}

###############################################################################
# VPC Flow Logs → S3 with Lifecycle
###############################################################################
resource "aws_s3_bucket" "flow_logs" {
  bucket        = "${local.name}-flow-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = false

  tags = merge(local.tags, { Name = "${local.name}-flow-logs" })
}

resource "aws_s3_bucket_versioning" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  bucket                  = aws_s3_bucket.flow_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    id     = "flow-log-retention"
    status = "Enabled"

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    transition {
      days          = 90
      storage_class = "GLACIER"
    }

    expiration {
      days = 365 # 1-year retention for compliance
    }
  }
}

resource "aws_flow_log" "this" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = "${aws_s3_bucket.flow_logs.arn}/flow-logs/"

  destination_options {
    file_format        = "parquet" # Parquet is cheaper to query via Athena
    per_hour_partition = true
  }

  tags = merge(local.tags, { Name = "${local.name}-flow-log" })
}

###############################################################################
# Data sources
###############################################################################
data "aws_caller_identity" "current" {}
