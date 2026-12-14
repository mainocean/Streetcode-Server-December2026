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

# HC-31: the API VM no longer faces the internet on port 80. Only the edge VM
# reaches it, by security group reference rather than by address.
resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id            = aws_security_group.app.id
  description                  = "HTTP to the API from the edge VM only"
  referenced_security_group_id = aws_security_group.edge.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}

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
  # has no NAT. Inbound stays closed by aws_security_group.app (port 80 from
  # the edge VM only, no SSH). The ALB stage moves this VM to a private
  # subnet (#36).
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

# HC-23: a stable public address. Without it the IP changes on every
# stop/start, and the admin has to look it up again. The Free plan bills an
# Elastic IP the same $0.005/h as an auto-assigned one, but also while the VM
# is stopped (about $3.65 a month in total). Later the address moves to the
# edge VM that fronts the site, so it is named after the site, not the VM.
resource "aws_eip" "site" {
  domain = "vpc"

  tags = {
    Name = "streetcode-site"
    Card = "HC-23"
  }
}

resource "aws_eip_association" "site" {
  allocation_id = aws_eip.site.id
  instance_id   = aws_instance.edge.id
}

# HC-31: the edge VM is the only public entry point. Host nginx (no Docker)
# serves the built client and proxies /api and /swagger to the API VM.
# t3.small: about $0.02/h, a fifth of the API VM.
resource "aws_security_group" "edge" {
  name        = "streetcode-edge"
  description = "Streetcode edge: the site on port 80 from allowed IPs only"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "edge_http" {
  security_group_id = aws_security_group.edge.id
  description       = "HTTP to the site"
  cidr_ipv4         = coalesce(var.http_cidr, var.admin_cidr)
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "edge_all" {
  security_group_id = aws_security_group.edge.id
  description       = "Outbound: packages and the API VM"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_instance" "edge" {
  ami           = data.aws_ami.oracle_linux_9.id
  instance_type = var.edge_instance_type
  key_name      = aws_key_pair.admin.key_name
  # Same subnet, so same AZ as the API VM: traffic between AZs is billed
  subnet_id              = aws_instance.app.subnet_id
  vpc_security_group_ids = [aws_security_group.edge.id]
  # No auto-assigned public IP: the Elastic IP is the only public address,
  # so the VM is never reachable on a throwaway one
  associate_public_ip_address = false

  lifecycle {
    # The AWS provider reads this flag back as true once the Elastic IP is
    # attached, and every plan would replace the VM. AWS shows no
    # auto-assigned address on it (checked: the only public IP is the EIP).
    ignore_changes = [associate_public_ip_address]
  }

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
    Name = "streetcode-edge"
    Card = "HC-31"
  }
}
