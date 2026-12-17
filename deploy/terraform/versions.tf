terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 7.0"
    }
  }

  # State in S3, lock in DynamoDB (deploy/bootstrap/tfstate.yaml). The bucket
  # name holds the account ID, so it comes from the git-ignored backend.hcl:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  default_tags {
    tags = {
      Project   = "streetcode"
      ManagedBy = "terraform"
      Card      = "HC-17"
    }
  }
}
