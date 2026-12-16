# Live resources from deploy/terraform, read-only here

data "aws_caller_identity" "current" {}

data "aws_vpc" "default" {
  default = true
}

# The API VM keeps MS SQL and Jenkins (HC-17)
data "aws_instance" "app" {
  filter {
    name   = "tag:Name"
    values = [var.app_instance_name]
  }
  filter {
    name   = "instance-state-name"
    values = ["pending", "running", "stopping", "stopped"]
  }
}

data "aws_security_group" "app" {
  vpc_id = data.aws_vpc.default.id
  name   = var.app_security_group_name
}

# AWS managed key of SSM Parameter Store (exists once the first
# SecureString is created: run the SSM step of deploy/eb/README.md first)
data "aws_kms_alias" "ssm" {
  name = "alias/aws/ssm"
}

# HC-38: the default subnets of every AZ. The ALB needs at least two AZs,
# and the instances spread over the same ones (regional EFS in each)
data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}
