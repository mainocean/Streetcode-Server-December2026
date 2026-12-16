output "eb_site_url" {
  description = "Site address; register <this>/oauth2/callback in the GitHub OAuth App"
  value       = "https://${local.site_host}"
}

output "route53_name_servers" {
  description = "Add these four NS records for domain_name in the parent zone (Cloudflare, brewly.online), then apply the rest"
  value       = aws_route53_zone.site.name_servers
}

output "eb_load_balancer_dns" {
  description = "The ALB behind the site address; answers only with the certificate for that name"
  value       = data.aws_lb.eb.dns_name
}

output "eb_ecr_repositories" {
  description = "Where Jenkins pushes the images"
  value       = { for k, r in aws_ecr_repository.eb : k => r.repository_url }
}

output "eb_versions_bucket" {
  description = "Where Jenkins uploads the application bundles"
  value       = aws_s3_bucket.eb_versions.bucket
}

output "app_private_ip" {
  description = "MS SQL address for the db_connection_string parameter (Server=<this>,1433;...)"
  value       = data.aws_instance.app.private_ip
}
