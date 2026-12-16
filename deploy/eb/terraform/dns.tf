# HC-38: domain for the load balancer.
#
#   brewly.online (Cloudflare DNS)
#     streetcodelab   4 x NS --> Route 53 hosted zone streetcodelab.brewly.online
#       (zone apex)   alias A -> the EB Application Load Balancer
#       _<token>...   CNAME for the ACM DNS validation
#
# Only the subdomain is delegated: the parent domain, its registrar
# (Namecheap) and its Cloudflare records stay as they are.
#
# Order (deploy/eb/README.md, "Domain and load balancer"): create the zone
# first (-target), add its four NS records in Cloudflare, then apply the
# rest. The certificate validation waits for the delegation,
# and the ALB listener cannot use a certificate that is not issued yet.

locals {
  # Empty site_subdomain: the site is the zone apex (an alias A record
  # works there, a CNAME would not)
  site_host = var.site_subdomain == "" ? var.domain_name : "${var.site_subdomain}.${var.domain_name}"
}

resource "aws_route53_zone" "site" {
  #checkov:skip=CKV2_AWS_38:DNSSEC for the subzone needs a DS record in Cloudflare and a KMS key; decide separately
  #checkov:skip=CKV2_AWS_39:query logging to CloudWatch costs money and nobody reads it for staging
  name    = var.domain_name
  comment = "Streetcode staging (HC-38), delegated from the parent zone"
}

resource "aws_acm_certificate" "site" {
  domain_name       = local.site_host
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "site_validation" {
  for_each = {
    for o in aws_acm_certificate.site.domain_validation_options : o.domain_name => {
      name   = o.resource_record_name
      type   = o.resource_record_type
      record = o.resource_record_value
    }
  }

  zone_id         = aws_route53_zone.site.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 300
  records         = [each.value.record]
  allow_overwrite = true
}

# Waits until ACM sees the record, so only after the NS delegation
resource "aws_acm_certificate_validation" "site" {
  certificate_arn         = aws_acm_certificate.site.arn
  validation_record_fqdns = [for r in aws_route53_record.site_validation : r.fqdn]

  timeouts {
    create = "30m"
  }
}

# The ALB belongs to the EB environment (EB creates and deletes it)
data "aws_lb" "eb" {
  arn = one(aws_elastic_beanstalk_environment.staging.load_balancers)
}

resource "aws_route53_record" "site" {
  zone_id = aws_route53_zone.site.zone_id
  name    = local.site_host
  type    = "A"

  alias {
    name                   = data.aws_lb.eb.dns_name
    zone_id                = data.aws_lb.eb.zone_id
    evaluate_target_health = true
  }
}
