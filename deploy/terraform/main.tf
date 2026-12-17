# Oracle publishes no AMIs in eu-north-1, so the image is imported into this
# account from Oracle's official AWS build (yum.oracle.com, SHA256 verified).
data "aws_ami" "oracle_linux_9" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "tag:Name"
    values = [var.ami_name_tag]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

data "aws_vpc" "default" {
  default = true
}

resource "aws_key_pair" "admin" {
  key_name   = "streetcode-admin"
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "aws_security_group" "app" {
  name = "streetcode-app"
  # Changing the description forces a replacement of the group, so it keeps
  # its original text: SSH now goes through SSM, see the note below.
  description = "Streetcode dev stand: SSH and HTTP from allowed IPs only, MS SQL never exposed"
  vpc_id      = data.aws_vpc.default.id
}

# No inbound SSH: admin access goes through SSM Session Manager
# (Default Host Management Configuration), see ~/.ssh/config ProxyCommand.

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.app.id
  description       = "Outbound: packages, container images, git"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_instance" "app" {
  ami                    = data.aws_ami.oracle_linux_9.id
  instance_type          = var.instance_type
  key_name               = aws_key_pair.admin.key_name
  vpc_security_group_ids = [aws_security_group.app.id]
  # Sonar "public network access": accepted for staging. The address serves
  # outbound traffic only (packages, container images, git): the default VPC
  # has no NAT. Inbound stays closed by aws_security_group.app (no port
  # open to the internet, no SSH; Elastic Beanstalk reaches MS SQL through
  # its own rule). The ALB stage moves this VM to a private subnet (#36).
  associate_public_ip_address = true

  # IMDSv2 only; hop limit 1 keeps containers away from instance credentials
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "streetcode-dev"
  }
}
