variable "region" {
  description = "AWS region for all resources"
  type        = string
  default     = "eu-central-1"
}

variable "aws_profile" {
  description = "AWS CLI profile (SSO, no static keys)"
  type        = string
  default     = "streetcode"
}

variable "admin_cidr" {
  description = "Your public IP as /32: the only source allowed to SSH"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && endswith(var.admin_cidr, "/32")
    error_message = "admin_cidr must be a single address, e.g. 203.0.113.10/32."
  }
}

variable "http_cidr" {
  description = "Who may open the site on port 80. Defaults to admin only: Swagger is on in the dev stand."
  type        = string
  default     = null
}

variable "ssh_public_key_path" {
  description = "Public half of the key used for SSH"
  type        = string
  default     = "~/.ssh/streetcode_aws.pub"
}

variable "instance_type" {
  description = "MS SQL needs >= 2 GB RAM; with the API, 4 GB (t3.medium)"
  type        = string
  default     = "t3.medium"
}

variable "root_volume_gb" {
  description = "Root disk size, GB"
  type        = number
  default     = 30
}

variable "ami_owner_id" {
  description = "AWS account that publishes the official Oracle Linux AMIs (verify before the first apply)"
  type        = string
  default     = "131827586825"
}
