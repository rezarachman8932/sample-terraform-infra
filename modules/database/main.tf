# =============================================================================
# Database Module - Multi-Tenant Data Layer with Isolation
# =============================================================================
# PostgreSQL with Row-Level Security
# MongoDB Atlas with namespace isolation
# S3 with tenant-prefixed paths
# =============================================================================

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
    }
    mongodbatlas = {
      source  = "mongodb/mongodbatlas"
      version = "~> 1.14"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

# -----------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------
variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "region_code" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "database_subnet_ids" {
  type = list(string)
}

variable "db_subnet_group_name" {
  type = string
}

variable "allowed_security_group_ids" {
  type    = list(string)
  default = []
}

# PostgreSQL Config
variable "postgresql_config" {
  type = object({
    version          = string
    instance_class   = string
    storage_gb       = number
    multi_az         = bool
    backup_retention = number
    enable_rls       = bool
  })
}

# MongoDB Config
variable "mongodb_config" {
  type = object({
    version       = string
    cluster_type  = string
    instance_size = string
    disk_size_gb  = number
    replication   = number
  })
}

variable "mongodb_atlas_project_id" {
  type    = string
  default = ""
}

# S3 Config
variable "enable_s3_versioning" {
  type    = bool
  default = true
}

variable "s3_lifecycle_rules" {
  type = list(object({
    id                     = string
    prefix                 = string
    enabled                = bool
    expiration_days        = number
    transition_days        = number
    transition_storage_class = string
  }))
  default = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

# -----------------------------------------------------------------------------
# Locals
# -----------------------------------------------------------------------------
locals {
  name_prefix = "${var.project_name}-${var.environment}-${var.region_code}"
  
  common_tags = merge(var.tags, {
    Module      = "database"
    Environment = var.environment
    Region      = var.region_code
  })
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# =============================================================================
# PostgreSQL RDS
# =============================================================================

# -----------------------------------------------------------------------------
# KMS Key for PostgreSQL Encryption
# -----------------------------------------------------------------------------
resource "aws_kms_key" "postgresql" {
  description             = "KMS key for PostgreSQL encryption - ${local.name_prefix}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow RDS to use the key"
        Effect = "Allow"
        Principal = {
          Service = "rds.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey"
        ]
        Resource = "*"
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_kms_alias" "postgresql" {
  name          = "alias/${local.name_prefix}-postgresql"
  target_key_id = aws_kms_key.postgresql.key_id
}

# -----------------------------------------------------------------------------
# Security Group for PostgreSQL
# -----------------------------------------------------------------------------
resource "aws_security_group" "postgresql" {
  name        = "${local.name_prefix}-postgresql-sg"
  description = "Security group for PostgreSQL RDS"
  vpc_id      = var.vpc_id
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-postgresql-sg"
  })
}

resource "aws_security_group_rule" "postgresql_ingress" {
  count = length(var.allowed_security_group_ids)
  
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.postgresql.id
  description              = "PostgreSQL access from allowed security groups"
}

resource "aws_security_group_rule" "postgresql_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.postgresql.id
}

# -----------------------------------------------------------------------------
# RDS Parameter Group with Performance Tuning
# -----------------------------------------------------------------------------
resource "aws_db_parameter_group" "postgresql" {
  name   = "${local.name_prefix}-postgresql-params"
  family = "postgres${var.postgresql_config.version}"
  
  # Performance parameters
  parameter {
    name  = "shared_buffers"
    value = "{DBInstanceClassMemory/4}"
  }
  
  parameter {
    name  = "effective_cache_size"
    value = "{DBInstanceClassMemory*3/4}"
  }
  
  parameter {
    name  = "maintenance_work_mem"
    value = "524288"  # 512MB
  }
  
  parameter {
    name  = "checkpoint_completion_target"
    value = "0.9"
  }
  
  parameter {
    name  = "wal_buffers"
    value = "65536"  # 64MB
  }
  
  parameter {
    name  = "default_statistics_target"
    value = "100"
  }
  
  parameter {
    name  = "random_page_cost"
    value = "1.1"
  }
  
  parameter {
    name  = "effective_io_concurrency"
    value = "200"
  }
  
  parameter {
    name  = "min_wal_size"
    value = "1024"  # 1GB
  }
  
  parameter {
    name  = "max_wal_size"
    value = "4096"  # 4GB
  }
  
  # Security parameters
  parameter {
    name  = "log_connections"
    value = "1"
  }
  
  parameter {
    name  = "log_disconnections"
    value = "1"
  }
  
  parameter {
    name  = "log_statement"
    value = "ddl"
  }
  
  parameter {
    name  = "log_min_duration_statement"
    value = "1000"  # Log queries > 1 second
  }
  
  # Row-Level Security
  parameter {
    name  = "row_security"
    value = "on"
    apply_method = "pending-reboot"
  }
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# RDS Master Password
# -----------------------------------------------------------------------------
resource "random_password" "postgresql_master" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "postgresql_master" {
  name        = "${var.project_name}/${var.environment}/postgresql/master"
  description = "PostgreSQL master credentials for ${local.name_prefix}"
  kms_key_id  = aws_kms_key.postgresql.arn
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "postgresql_master" {
  secret_id = aws_secretsmanager_secret.postgresql_master.id
  secret_string = jsonencode({
    username = "kcadmin"
    password = random_password.postgresql_master.result
    engine   = "postgres"
    host     = aws_db_instance.postgresql.endpoint
    port     = 5432
    dbname   = "knowledge_catalyst"
  })
}

# -----------------------------------------------------------------------------
# RDS Instance
# -----------------------------------------------------------------------------
resource "aws_db_instance" "postgresql" {
  identifier = "${local.name_prefix}-postgresql"
  
  # Engine
  engine               = "postgres"
  engine_version       = var.postgresql_config.version
  instance_class       = var.postgresql_config.instance_class
  
  # Storage
  allocated_storage     = var.postgresql_config.storage_gb
  max_allocated_storage = var.postgresql_config.storage_gb * 2
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id           = aws_kms_key.postgresql.arn
  
  # Database
  db_name  = "knowledge_catalyst"
  username = "kcadmin"
  password = random_password.postgresql_master.result
  port     = 5432
  
  # Network
  db_subnet_group_name   = var.db_subnet_group_name
  vpc_security_group_ids = [aws_security_group.postgresql.id]
  publicly_accessible    = false
  multi_az              = var.postgresql_config.multi_az
  
  # Parameters
  parameter_group_name = aws_db_parameter_group.postgresql.name
  
  # Backup
  backup_retention_period   = var.postgresql_config.backup_retention
  backup_window            = "03:00-04:00"
  maintenance_window       = "sun:04:00-sun:05:00"
  copy_tags_to_snapshot    = true
  delete_automated_backups = false
  
  # Monitoring
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
  performance_insights_kms_key_id       = aws_kms_key.postgresql.arn
  monitoring_interval                   = 60
  monitoring_role_arn                  = aws_iam_role.rds_monitoring.arn
  enabled_cloudwatch_logs_exports      = ["postgresql", "upgrade"]
  
  # Protection
  deletion_protection = var.environment == "production"
  skip_final_snapshot = var.environment != "production"
  final_snapshot_identifier = var.environment == "production" ? "${local.name_prefix}-postgresql-final" : null
  
  # Auto minor version upgrade
  auto_minor_version_upgrade = true
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# RDS Monitoring Role
# -----------------------------------------------------------------------------
resource "aws_iam_role" "rds_monitoring" {
  name = "${local.name_prefix}-rds-monitoring-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "monitoring.rds.amazonaws.com"
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# -----------------------------------------------------------------------------
# Read Replicas (Production only)
# -----------------------------------------------------------------------------
resource "aws_db_instance" "postgresql_replica" {
  count = var.environment == "production" ? 2 : 0
  
  identifier          = "${local.name_prefix}-postgresql-replica-${count.index + 1}"
  replicate_source_db = aws_db_instance.postgresql.identifier
  
  instance_class = var.postgresql_config.instance_class
  
  storage_encrypted = true
  kms_key_id       = aws_kms_key.postgresql.arn
  
  vpc_security_group_ids = [aws_security_group.postgresql.id]
  publicly_accessible    = false
  
  parameter_group_name = aws_db_parameter_group.postgresql.name
  
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
  performance_insights_kms_key_id       = aws_kms_key.postgresql.arn
  monitoring_interval                   = 60
  monitoring_role_arn                  = aws_iam_role.rds_monitoring.arn
  
  auto_minor_version_upgrade = true
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-postgresql-replica-${count.index + 1}"
    Role = "replica"
  })
}

# =============================================================================
# S3 Buckets for Multi-Tenant Storage
# =============================================================================

# -----------------------------------------------------------------------------
# KMS Key for S3 Encryption
# -----------------------------------------------------------------------------
resource "aws_kms_key" "s3" {
  description             = "KMS key for S3 encryption - ${local.name_prefix}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  
  tags = local.common_tags
}

resource "aws_kms_alias" "s3" {
  name          = "alias/${local.name_prefix}-s3"
  target_key_id = aws_kms_key.s3.key_id
}

# -----------------------------------------------------------------------------
# Primary Data Bucket (Documents, Credentials)
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "data" {
  bucket = "${local.name_prefix}-data-${data.aws_caller_identity.current.account_id}"
  
  tags = merge(local.common_tags, {
    Name    = "${local.name_prefix}-data"
    Purpose = "credential-documents"
  })
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration {
    status = var.enable_s3_versioning ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = aws_s3_bucket.data.id
  
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.s3.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "data" {
  bucket = aws_s3_bucket.data.id
  
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_logging" "data" {
  bucket = aws_s3_bucket.data.id
  
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access-logs/data/"
}

# -----------------------------------------------------------------------------
# Backup Bucket
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "backups" {
  bucket = "${local.name_prefix}-backups-${data.aws_caller_identity.current.account_id}"
  
  tags = merge(local.common_tags, {
    Name    = "${local.name_prefix}-backups"
    Purpose = "database-backups"
  })
}

resource "aws_s3_bucket_versioning" "backups" {
  bucket = aws_s3_bucket.backups.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.s3.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket = aws_s3_bucket.backups.id
  
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  
  rule {
    id     = "transition-to-glacier"
    status = "Enabled"
    
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    
    transition {
      days          = 90
      storage_class = "GLACIER"
    }
    
    expiration {
      days = 365
    }
    
    noncurrent_version_transition {
      noncurrent_days = 30
      storage_class   = "GLACIER"
    }
    
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# -----------------------------------------------------------------------------
# Logs Bucket
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "logs" {
  bucket = "${local.name_prefix}-logs-${data.aws_caller_identity.current.account_id}"
  
  tags = merge(local.common_tags, {
    Name    = "${local.name_prefix}-logs"
    Purpose = "access-logs"
  })
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id
  
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  
  rule {
    id     = "cleanup-old-logs"
    status = "Enabled"
    
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    
    expiration {
      days = 90
    }
  }
}

# S3 bucket policy for S3 access logging
resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3ServerAccessLogsPolicy"
        Effect = "Allow"
        Principal = {
          Service = "logging.s3.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.logs.arn}/*"
        Condition = {
          ArnLike = {
            "aws:SourceArn" = "arn:aws:s3:::${local.name_prefix}-*"
          }
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
}

# =============================================================================
# SQL Scripts for Multi-Tenant RLS Setup
# =============================================================================
resource "local_file" "rls_setup" {
  filename = "${path.module}/scripts/setup_rls.sql"
  content  = <<-SQL
-- =============================================================================
-- Row-Level Security Setup for Multi-Tenant Isolation
-- Knowledge Catalyst - PostgreSQL RLS Configuration
-- =============================================================================

-- Enable Row Level Security
ALTER TABLE credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE users ENABLE ROW LEVEL SECURITY;
ALTER TABLE organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_logs ENABLE ROW LEVEL SECURITY;

-- Create tenant context function
CREATE OR REPLACE FUNCTION current_tenant_id() 
RETURNS UUID AS $$
BEGIN
    RETURN NULLIF(current_setting('app.tenant_id', TRUE), '')::UUID;
EXCEPTION
    WHEN OTHERS THEN
        RETURN NULL;
END;
$$ LANGUAGE plpgsql STABLE;

-- Create policies for credentials table
CREATE POLICY tenant_isolation_policy ON credentials
    USING (tenant_id = current_tenant_id());

CREATE POLICY tenant_insert_policy ON credentials
    FOR INSERT
    WITH CHECK (tenant_id = current_tenant_id());

CREATE POLICY tenant_update_policy ON credentials
    FOR UPDATE
    USING (tenant_id = current_tenant_id())
    WITH CHECK (tenant_id = current_tenant_id());

CREATE POLICY tenant_delete_policy ON credentials
    FOR DELETE
    USING (tenant_id = current_tenant_id());

-- Create policies for verifications table
CREATE POLICY tenant_isolation_policy ON verifications
    USING (tenant_id = current_tenant_id());

-- Create policies for users table
CREATE POLICY tenant_isolation_policy ON users
    USING (tenant_id = current_tenant_id() OR tenant_id IS NULL);

-- Create policies for organizations table
CREATE POLICY tenant_isolation_policy ON organizations
    USING (id = current_tenant_id());

-- Create policies for audit_logs table
CREATE POLICY tenant_isolation_policy ON audit_logs
    USING (tenant_id = current_tenant_id());

-- Create index for tenant isolation performance
CREATE INDEX IF NOT EXISTS idx_credentials_tenant_id ON credentials(tenant_id);
CREATE INDEX IF NOT EXISTS idx_verifications_tenant_id ON verifications(tenant_id);
CREATE INDEX IF NOT EXISTS idx_users_tenant_id ON users(tenant_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_tenant_id ON audit_logs(tenant_id);

-- Create application role with RLS bypass disabled
CREATE ROLE kc_application NOINHERIT;
ALTER ROLE kc_application SET row_security = on;

-- Grant permissions
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO kc_application;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO kc_application;

-- Admin role with RLS bypass for maintenance
CREATE ROLE kc_admin NOINHERIT;
ALTER ROLE kc_admin SET row_security = off;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO kc_admin;

COMMENT ON POLICY tenant_isolation_policy ON credentials IS 
    'Enforces tenant isolation - users can only see their own tenant data';
SQL
}

# =============================================================================
# Outputs
# =============================================================================
output "postgresql_endpoint" {
  description = "PostgreSQL endpoint"
  value       = aws_db_instance.postgresql.endpoint
}

output "postgresql_port" {
  description = "PostgreSQL port"
  value       = aws_db_instance.postgresql.port
}

output "postgresql_database_name" {
  description = "PostgreSQL database name"
  value       = aws_db_instance.postgresql.db_name
}

output "postgresql_secret_arn" {
  description = "ARN of the PostgreSQL master credentials secret"
  value       = aws_secretsmanager_secret.postgresql_master.arn
}

output "postgresql_security_group_id" {
  description = "PostgreSQL security group ID"
  value       = aws_security_group.postgresql.id
}

output "postgresql_kms_key_arn" {
  description = "PostgreSQL KMS key ARN"
  value       = aws_kms_key.postgresql.arn
}

output "postgresql_replica_endpoints" {
  description = "PostgreSQL replica endpoints"
  value       = aws_db_instance.postgresql_replica[*].endpoint
}

output "s3_data_bucket" {
  description = "S3 data bucket name"
  value       = aws_s3_bucket.data.id
}

output "s3_data_bucket_arn" {
  description = "S3 data bucket ARN"
  value       = aws_s3_bucket.data.arn
}

output "s3_backups_bucket" {
  description = "S3 backups bucket name"
  value       = aws_s3_bucket.backups.id
}

output "s3_logs_bucket" {
  description = "S3 logs bucket name"
  value       = aws_s3_bucket.logs.id
}

output "s3_kms_key_arn" {
  description = "S3 KMS key ARN"
  value       = aws_kms_key.s3.arn
}
