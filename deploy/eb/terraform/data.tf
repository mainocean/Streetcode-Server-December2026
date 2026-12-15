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

data "aws_subnet" "app" {
  id = data.aws_instance.app.subnet_id
}
