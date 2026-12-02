output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "ecr_registry" {
  value = split("/", aws_ecr_repository.app.repository_url)[0]
}

output "app_role_arn" {
  value = aws_iam_role.app.arn
}

output "grafana_role_arn" {
  value = aws_iam_role.grafana.arn
}

output "app_namespace" {
  value = var.app_namespace
}

output "app_service_account" {
  value = var.app_service_account
}

output "monitoring_namespace" {
  value = var.monitoring_namespace
}
