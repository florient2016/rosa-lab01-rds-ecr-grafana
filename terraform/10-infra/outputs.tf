output "vpc_id" {
  value = local.vpc_id
}

output "rds_endpoint" {
  description = "Hostname of the PostgreSQL instance."
  value       = aws_db_instance.postgres.address
}

output "rds_port" {
  value = aws_db_instance.postgres.port
}

output "rds_db_name" {
  value = aws_db_instance.postgres.db_name
}

output "rds_identifier" {
  value = aws_db_instance.postgres.identifier
}

output "rds_master_secret_arn" {
  description = "Secrets Manager secret managed by RDS (username / password)."
  value       = aws_db_instance.postgres.master_user_secret[0].secret_arn
}

output "app_bucket_name" {
  value = aws_s3_bucket.app.bucket
}

output "app_bucket_arn" {
  value = aws_s3_bucket.app.arn
}

output "bastion_instance_id" {
  value = var.enable_bastion ? aws_instance.bastion[0].id : null
}
