# HC-35: Elastic Beanstalk staging, a root module of its own.
#
# Separate state (deploy/eb/terraform/terraform.tfstate, git-ignored) from
# the live stand in deploy/terraform: a plan or destroy here can never touch
# the edge VM, the API VM or the HC-26 schedule. The live resources this
# module needs (VPC, the API VM, its security group) are read with data
# sources, never managed.
terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 7.0"
    }
  }

  backend "local" {
    path = "terraform.tfstate"
  }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  default_tags {
    tags = {
      Project   = "streetcode"
      ManagedBy = "terraform"
      Card      = "HC-35"
      Stack     = var.name_prefix
    }
  }
}
