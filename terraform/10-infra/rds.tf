resource "aws_db_subnet_group" "this" {
  name       = "${local.name_prefix}-db"
  subnet_ids = aws_subnet.db[*].id

  tags = {
    Name = "${local.name_prefix}-db"
  }
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds"
  description = "PostgreSQL access from ROSA worker subnets and the bastion"
  vpc_id      = local.vpc_id

  tags = {
    Name = "${local.name_prefix}-rds"
  }
}

# Pods leave the node with the node IP (OVN-Kubernetes SNAT), so the
# worker subnets CIDRs are the right source.
resource "aws_vpc_security_group_ingress_rule" "rds_from_workers" {
  for_each          = toset(local.cluster_subnet_cidrs)
  security_group_id = aws_security_group.rds.id
  description       = "PostgreSQL from ROSA workers ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_bastion" {
  count                        = var.enable_bastion ? 1 : 0
  security_group_id            = aws_security_group.rds.id
  description                  = "PostgreSQL from bastion"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.bastion[0].id
}

resource "aws_db_parameter_group" "this" {
  name   = "${local.name_prefix}-pg${split(".", var.db_engine_version)[0]}"
  family = "postgres${split(".", var.db_engine_version)[0]}"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "500"
  }

  tags = {
    Name = "${local.name_prefix}-pg"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# RDS creates this log group on first export; owning it in Terraform gives
# it a retention and makes sure terraform destroy removes it.
resource "aws_cloudwatch_log_group" "rds" {
  name              = "/aws/rds/instance/${local.name_prefix}-postgres/postgresql"
  retention_in_days = 7
}

resource "aws_db_instance" "postgres" {
  identifier     = "${local.name_prefix}-postgres"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  db_name  = var.db_name
  username = var.db_username
  # The master password is generated and rotated by RDS in Secrets Manager.
  # It never appears in the Terraform state.
  manage_master_user_password = true

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  publicly_accessible    = false
  multi_az               = var.db_multi_az

  backup_retention_period         = var.db_backup_retention_days
  enabled_cloudwatch_logs_exports = ["postgresql"]
  auto_minor_version_upgrade      = true
  copy_tags_to_snapshot           = true

  # Lab settings: the whole stack must be destroyable in one command.
  # In production set deletion_protection = true and skip_final_snapshot = false.
  deletion_protection      = false
  skip_final_snapshot      = true
  delete_automated_backups = true # also removes the rds:<id>-<date> automated snapshots
  apply_immediately        = true

  tags = {
    Name = "${local.name_prefix}-postgres"
  }

  depends_on = [aws_cloudwatch_log_group.rds]
}
