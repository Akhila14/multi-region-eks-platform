###############################################################################
# EventsPlatform – Production Environment
# Regions: us-east-1 (primary), ap-south-1 (secondary)
# Run: terraform init && terraform apply -var-file=prod.tfvars
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  # Remote state in S3 — see state-management.md for bucket/table setup
  backend "s3" {
    bucket         = "eventsplatform-terraform-state-prod"
    key            = "prod/us-east-1/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "eventsplatform-terraform-locks"
    role_arn       = "arn:aws:iam::PROD_ACCOUNT_ID:role/TerraformStateRole"
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  alias  = "use1"
  region = "us-east-1"

  default_tags {
    tags = {
      Environment = "prod"
      ManagedBy   = "terraform"
      CostCenter  = "platform"
      Repo        = "github.com/eventsplatform/infra"
    }
  }
}

provider "aws" {
  alias  = "aps1"
  region = "ap-south-1"

  default_tags {
    tags = {
      Environment = "prod"
      ManagedBy   = "terraform"
      CostCenter  = "platform"
      Repo        = "github.com/eventsplatform/infra"
    }
  }
}

###############################################################################
# Transit Gateway (us-east-1 owns it; ap-south-1 attaches via RAM share)
###############################################################################
resource "aws_ec2_transit_gateway" "main" {
  provider    = aws.use1
  description = "EventsPlatform prod cross-region TGW"

  amazon_side_asn                 = 64512
  auto_accept_shared_attachments  = "disable"
  default_route_table_association = "enable"
  default_route_table_propagation = "enable"
  dns_support                     = "enable"
  vpn_ecmp_support                = "enable"

  tags = { Name = "eventsplatform-prod-tgw" }
}

###############################################################################
# VPC – us-east-1
###############################################################################
module "vpc_use1" {
  source   = "../../modules/vpc"
  providers = { aws = aws.use1 }

  project            = "eventsplatform"
  environment        = "prod"
  aws_region         = "us-east-1"
  region_short       = "use1"
  vpc_cidr           = "10.0.0.0/16"
  availability_zones = ["us-east-1a", "us-east-1b", "us-east-1c"]
  transit_gateway_id = aws_ec2_transit_gateway.main.id
  tgw_destination_cidr = "10.1.0.0/16" # ap-south-1 CIDR
}

###############################################################################
# VPC – ap-south-1
###############################################################################
module "vpc_aps1" {
  source   = "../../modules/vpc"
  providers = { aws = aws.aps1 }

  project            = "eventsplatform"
  environment        = "prod"
  aws_region         = "ap-south-1"
  region_short       = "aps1"
  vpc_cidr           = "10.1.0.0/16"
  availability_zones = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]
  transit_gateway_id = aws_ec2_transit_gateway.main.id  # cross-region peering via TGW
  tgw_destination_cidr = "10.0.0.0/16" # us-east-1 CIDR
}

###############################################################################
# EKS – us-east-1
###############################################################################
module "eks_use1" {
  source   = "../../modules/eks"
  providers = { aws = aws.use1 }

  project            = "eventsplatform"
  environment        = "prod"
  region_short       = "use1"
  kubernetes_version = "1.30"

  vpc_id             = module.vpc_use1.vpc_id
  vpc_cidr           = module.vpc_use1.vpc_cidr_block
  private_subnet_ids = module.vpc_use1.private_subnet_ids
  public_subnet_ids  = module.vpc_use1.public_subnet_ids

  on_demand_instance_types = ["m6i.xlarge", "m6a.xlarge"]
  on_demand_desired        = 3
  on_demand_min            = 3
  on_demand_max            = 15

  spot_instance_types = ["m6i.2xlarge", "m6a.2xlarge", "c6i.2xlarge", "c5.2xlarge", "m5.2xlarge"]
  spot_desired        = 10
  spot_min            = 5
  spot_max            = 80
}

###############################################################################
# EKS – ap-south-1
###############################################################################
module "eks_aps1" {
  source   = "../../modules/eks"
  providers = { aws = aws.aps1 }

  project            = "eventsplatform"
  environment        = "prod"
  region_short       = "aps1"
  kubernetes_version = "1.30"

  vpc_id             = module.vpc_aps1.vpc_id
  vpc_cidr           = module.vpc_aps1.vpc_cidr_block
  private_subnet_ids = module.vpc_aps1.private_subnet_ids
  public_subnet_ids  = module.vpc_aps1.public_subnet_ids

  on_demand_instance_types = ["m6i.xlarge", "m6a.xlarge"]
  on_demand_desired        = 3
  on_demand_min            = 3
  on_demand_max            = 15

  spot_instance_types = ["m6i.2xlarge", "m6a.2xlarge", "c6i.2xlarge"]
  spot_desired        = 8
  spot_min            = 3
  spot_max            = 60
}
