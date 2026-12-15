output "eb_public_ip" {
  description = "Elastic IP that EB gave the single instance (kept while the environment exists)"
  value       = aws_elastic_beanstalk_environment.staging.endpoint_url
}

output "eb_site_url" {
  description = "Site address; register <this>/oauth2/callback in the GitHub OAuth App"
  value       = "https://${replace(aws_elastic_beanstalk_environment.staging.endpoint_url, ".", "-")}.sslip.io"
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
