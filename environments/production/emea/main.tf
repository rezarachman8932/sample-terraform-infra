# =============================================================================
# Knowledge Catalyst - Production EMEA Environment
# =============================================================================
# Region: eu-west-1 (Ireland)
# Multi-AZ deployment for European institutional clients
# GDPR compliant with data residency enforcement
# =============================================================================

terraform {
  required_version = ">= 1.6.0"

  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.23"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.11"
    }
  }
}

# -----------------------------------------------------------------------------
# Providers
# -----------------------------------------------------------------------------

provider "aws" {
  region = local.aws_region

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias  = "dr"
  region = local.dr_region

  default_tags {
    tags = local.common_tags
  }
}

provider "kubernetes" {
  host                   = module.kubernetes.cluster_endpoint
  cluster_ca_certificate = base64decode(module.kubernetes.cluster_ca_certificate)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.kubernetes.cluster_name]
  }
}

provider "helm" {
  kubernetes {
    host                   = module.kubernetes.cluster_endpoint
    cluster_ca_certificate = base64decode(module.kubernetes.cluster_ca_certificate)
    exec {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.kubernetes.cluster_name]
    }
  }
}

# -----------------------------------------------------------------------------
# Local Variables
# -----------------------------------------------------------------------------

locals {
  environment = "production"
  region_code = "emea"
  aws_region  = "eu-west-1"
  dr_region   = "eu-central-1"

  # EMEA-specific availability zones
  availability_zones = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]

  # GDPR-compliant naming
  name_prefix = "kc-${local.environment}-${local.region_code}"

  # Common tags for all resources
  common_tags = {
    Environment       = local.environment
    Region            = local.region_code
    Project           = "knowledge-catalyst"
    ManagedBy         = "terraform"
    Owner             = "platform-team"
    CostCenter        = "infrastructure"
    DataClassification = "confidential"
    Compliance        = "gdpr,iso27001"
  }

  # EMEA-specific network configuration
  vpc_cidr = "10.1.0.0/16"

  # Production EMEA sizing (scaled for European market)
  node_pools = {
    system = {
      instance_types = ["m6i.large", "m5.large"]
      min_size       = 2
      max_size       = 4
      desired_size   = 2
      labels = {
        "node-type" = "system"
      }
      taints = []
    }
    application = {
      instance_types = ["m6i.xlarge", "m5.xlarge", "m6a.xlarge"]
      min_size       = 3
      max_size       = 25
      desired_size   = 5
      labels = {
        "node-type" = "application"
      }
      taints = []
    }
    kafka = {
      instance_types = ["r6i.xlarge", "r5.xlarge"]
      min_size       = 3
      max_size       = 9
      desired_size   = 3
      labels = {
        "node-type" = "kafka"
      }
      taints = [{
        key    = "dedicated"
        value  = "kafka"
        effect = "NO_SCHEDULE"
      }]
    }
    workflow = {
      instance_types = ["c6i.xlarge", "c5.xlarge"]
      min_size       = 2
      max_size       = 12
      desired_size   = 3
      labels = {
        "node-type" = "workflow"
      }
      taints = [{
        key    = "dedicated"
        value  = "workflow"
        effect = "NO_SCHEDULE"
      }]
    }
  }

  # Database configuration
  database_config = {
    instance_class         = "db.r6g.xlarge"
    allocated_storage      = 500
    max_allocated_storage  = 2000
    multi_az               = true
    backup_retention_period = 35
    read_replica_count     = 2
    performance_insights   = true
  }

  # Kafka configuration
  kafka_config = {
    broker_count         = 3
    instance_type        = "kafka.m5.xlarge"
    ebs_volume_size      = 1000
    kafka_version        = "3.6.0"
  }

  # GDPR-specific data retention
  data_retention = {
    audit_logs_days      = 2555  # 7 years for GDPR compliance
    application_logs_days = 90
    metrics_days         = 90
    backups_days         = 35
  }
}

# -----------------------------------------------------------------------------
# Networking Module
# -----------------------------------------------------------------------------

module "networking" {
  source = "../../../modules/networking"

  environment        = local.environment
  region_code        = local.region_code
  vpc_cidr           = local.vpc_cidr
  availability_zones = local.availability_zones

  # Enable all production networking features
  enable_nat_gateway     = true
  single_nat_gateway     = false  # HA: NAT per AZ
  enable_vpn_gateway     = true
  enable_transit_gateway = true

  # VPC Endpoints for private AWS access (GDPR data locality)
  enable_vpc_endpoints = true
  vpc_endpoints = [
    "s3",
    "dynamodb",
    "ecr.api",
    "ecr.dkr",
    "ecs",
    "eks",
    "elasticloadbalancing",
    "ec2",
    "ec2messages",
    "ssm",
    "ssmmessages",
    "logs",
    "monitoring",
    "kms",
    "secretsmanager",
    "sts",
    "sqs",
    "sns",
    "kafka-bootstrap"
  ]

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Security Module
# -----------------------------------------------------------------------------

module "security" {
  source = "../../../modules/security"

  environment  = local.environment
  region_code  = local.region_code
  vpc_id       = module.networking.vpc_id

  # WAF Configuration with GDPR-specific rules
  enable_waf                  = true
  waf_rate_limit              = 2000
  waf_block_ip_reputation     = true
  waf_block_bad_inputs        = true
  enable_geo_blocking         = false  # EMEA serves global
  allowed_countries           = []

  # Shield Advanced for DDoS protection
  enable_shield_advanced = true

  # GDPR-compliant KMS configuration
  kms_key_rotation        = true
  kms_deletion_window     = 30
  enable_key_replication  = true
  kms_replica_region      = local.dr_region

  # Security Groups
  allowed_cidr_blocks = [
    local.vpc_cidr,
    "10.0.0.0/16",  # APAC VPC
    "10.2.0.0/16"   # Americas VPC
  ]

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Kubernetes Module
# -----------------------------------------------------------------------------

module "kubernetes" {
  source = "../../../modules/kubernetes"

  environment        = local.environment
  region_code        = local.region_code
  cluster_name       = "${local.name_prefix}-eks"
  kubernetes_version = "1.29"

  vpc_id             = module.networking.vpc_id
  subnet_ids         = module.networking.private_subnet_ids

  node_pools = local.node_pools

  # Cluster add-ons
  enable_cluster_autoscaler = true
  enable_metrics_server     = true
  enable_aws_load_balancer  = true
  enable_external_dns       = true
  enable_cert_manager       = true
  enable_ingress_nginx      = true

  # OIDC for service accounts
  enable_irsa = true

  # Encryption
  cluster_encryption_config = {
    provider_key_arn = module.security.kms_key_arn
    resources        = ["secrets"]
  }

  # Logging (GDPR audit requirements)
  cluster_enabled_log_types = [
    "api",
    "audit",
    "authenticator",
    "controllerManager",
    "scheduler"
  ]
  log_retention_days = local.data_retention.audit_logs_days

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Database Module (PostgreSQL with GDPR compliance)
# -----------------------------------------------------------------------------

module "database" {
  source = "../../../modules/database"

  environment  = local.environment
  region_code  = local.region_code
  vpc_id       = module.networking.vpc_id
  subnet_ids   = module.networking.database_subnet_ids

  # PostgreSQL Configuration
  engine_version        = "16.1"
  instance_class        = local.database_config.instance_class
  allocated_storage     = local.database_config.allocated_storage
  max_allocated_storage = local.database_config.max_allocated_storage
  multi_az              = local.database_config.multi_az
  storage_encrypted     = true
  kms_key_id            = module.security.kms_key_arn

  # GDPR-compliant backup retention
  backup_retention_period      = local.database_config.backup_retention_period
  backup_window                = "02:00-03:00"
  maintenance_window           = "sun:03:00-sun:04:00"
  delete_automated_backups     = false
  copy_tags_to_snapshot        = true
  skip_final_snapshot          = false
  final_snapshot_identifier    = "${local.name_prefix}-final-snapshot"

  # Read Replicas
  read_replica_count = local.database_config.read_replica_count

  # Performance Insights (GDPR compliant - no PII in queries)
  performance_insights_enabled          = local.database_config.performance_insights
  performance_insights_retention_period = 7
  performance_insights_kms_key_id       = module.security.kms_key_arn

  # Enhanced Monitoring
  monitoring_interval = 60
  monitoring_role_arn = module.security.rds_monitoring_role_arn

  # Cross-region replication for DR
  enable_cross_region_replica = true
  replica_region              = local.dr_region

  # Security
  security_group_ids = [module.security.database_security_group_id]

  # Parameter groups optimized for multi-tenant RLS
  parameter_group_family = "postgres16"
  parameters = {
    "shared_preload_libraries"     = "pg_stat_statements,pgaudit"
    "log_statement"                = "ddl"
    "log_min_duration_statement"   = "1000"
    "pgaudit.log"                  = "ddl,role,write"  # GDPR audit
    "row_security"                 = "on"
    "max_connections"              = "500"
    "shared_buffers"               = "{DBInstanceClassMemory/4}"
    "effective_cache_size"         = "{DBInstanceClassMemory*3/4}"
  }

  # S3 buckets for data exports (GDPR DSAR compliance)
  enable_s3_export = true
  s3_export_bucket = "${local.name_prefix}-data-exports"

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Messaging Module (Kafka + RabbitMQ)
# -----------------------------------------------------------------------------

module "messaging" {
  source = "../../../modules/messaging"

  environment  = local.environment
  region_code  = local.region_code
  vpc_id       = module.networking.vpc_id
  subnet_ids   = module.networking.private_subnet_ids

  # MSK Kafka Configuration
  kafka_version         = local.kafka_config.kafka_version
  number_of_broker_nodes = local.kafka_config.broker_count
  broker_instance_type  = local.kafka_config.instance_type
  ebs_volume_size       = local.kafka_config.ebs_volume_size

  # Kafka Security
  encryption_in_transit = "TLS"
  encryption_at_rest    = true
  kms_key_arn           = module.security.kms_key_arn

  # Authentication
  client_authentication = {
    sasl = {
      iam = true
    }
    tls = true
  }

  # Kafka Configuration
  kafka_configuration = {
    "auto.create.topics.enable"         = "false"
    "default.replication.factor"        = "3"
    "min.insync.replicas"               = "2"
    "num.partitions"                    = "12"
    "log.retention.hours"               = "168"
    "log.retention.bytes"               = "-1"
    "unclean.leader.election.enable"    = "false"
  }

  # RabbitMQ Configuration
  enable_rabbitmq          = true
  rabbitmq_instance_type   = "mq.m5.large"
  rabbitmq_deployment_mode = "CLUSTER_MULTI_AZ"
  rabbitmq_engine_version  = "3.11.20"

  # Security Groups
  kafka_security_group_ids    = [module.security.kafka_security_group_id]
  rabbitmq_security_group_ids = [module.security.rabbitmq_security_group_id]

  # CloudWatch Logging
  enable_cloudwatch_logs = true
  log_retention_days     = local.data_retention.application_logs_days

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Monitoring Module
# -----------------------------------------------------------------------------

module "monitoring" {
  source = "../../../modules/monitoring"

  environment    = local.environment
  region_code    = local.region_code
  cluster_name   = module.kubernetes.cluster_name
  vpc_id         = module.networking.vpc_id

  # Prometheus Configuration
  prometheus_retention_days = local.data_retention.metrics_days
  prometheus_storage_size   = "100Gi"
  prometheus_replicas       = 2

  # Grafana Configuration
  grafana_replicas      = 2
  grafana_admin_password = "" # Retrieved from Secrets Manager

  # AlertManager Configuration
  alertmanager_replicas = 3
  alert_channels = {
    slack = {
      critical = "#alerts-emea-critical"
      warning  = "#alerts-emea-warning"
    }
    pagerduty = {
      enabled = true
    }
  }

  # CloudWatch Container Insights
  enable_container_insights = true

  # X-Ray Tracing
  enable_xray = true

  # Custom Dashboards for EMEA compliance
  custom_dashboards = [
    "kubernetes-overview",
    "postgresql-performance",
    "kafka-monitoring",
    "nginx-ingress",
    "tenant-usage",
    "gdpr-audit",        # GDPR-specific dashboard
    "data-residency"     # Data locality tracking
  ]

  # GDPR-compliant alerting
  alert_rules = {
    gdpr_data_access = {
      expr     = "increase(api_pii_access_total[5m]) > 100"
      severity = "warning"
      message  = "High PII access rate detected in EMEA region"
    }
    cross_region_transfer = {
      expr     = "increase(data_cross_region_transfer_bytes_total[1h]) > 1073741824"
      severity = "critical"
      message  = "Large cross-region data transfer detected (>1GB/hour)"
    }
  }

  tags = local.common_tags

  depends_on = [module.kubernetes]
}

# -----------------------------------------------------------------------------
# Frontend Module
# -----------------------------------------------------------------------------

module "frontend" {
  source = "../../../modules/frontend"

  environment  = local.environment
  region_code  = local.region_code
  vpc_id       = module.networking.vpc_id
  subnet_ids   = module.networking.public_subnet_ids

  # ECS Configuration for SSR
  enable_ecs         = true
  ecs_cluster_name   = "${local.name_prefix}-frontend"
  ecs_desired_count  = 3
  ecs_cpu            = 1024
  ecs_memory         = 2048

  # ALB Configuration
  enable_alb                = true
  alb_internal              = false
  alb_ssl_policy            = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  alb_certificate_arn       = data.aws_acm_certificate.emea.arn
  alb_access_logs_enabled   = true
  alb_access_logs_bucket    = "${local.name_prefix}-alb-logs"

  # Health Check
  health_check_path     = "/api/health"
  health_check_interval = 30

  # Auto Scaling
  autoscaling_min_capacity     = 3
  autoscaling_max_capacity     = 15
  autoscaling_target_cpu       = 70
  autoscaling_scale_in_cooldown  = 300
  autoscaling_scale_out_cooldown = 60

  # Security
  security_group_ids = [module.security.frontend_security_group_id]
  waf_acl_arn        = module.security.waf_acl_arn

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Secrets Module (HashiCorp Vault)
# -----------------------------------------------------------------------------

module "secrets" {
  source = "../../../modules/secrets"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name
  vpc_id       = module.networking.vpc_id

  # Vault Configuration
  vault_replicas    = 3
  vault_storage     = "100Gi"
  vault_auto_unseal = true
  vault_kms_key_arn = module.security.kms_key_arn

  # OIDC Integration
  enable_kubernetes_auth = true
  oidc_provider_arn      = module.kubernetes.oidc_provider_arn
  oidc_provider_url      = module.kubernetes.oidc_provider_url

  # Audit Logging (GDPR requirement)
  enable_audit_logging = true
  audit_log_path       = "s3://${local.name_prefix}-audit-logs/vault/"

  # Secret Engines
  enable_kv_engine       = true
  enable_database_engine = true
  enable_aws_engine      = true
  enable_transit_engine  = true

  tags = local.common_tags

  depends_on = [module.kubernetes, module.security]
}

# -----------------------------------------------------------------------------
# Feature Flags Module
# -----------------------------------------------------------------------------

module "feature_flags" {
  source = "../../../modules/feature-flags"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name

  # Unleash Configuration
  unleash_replicas     = 2
  unleash_database_url = module.database.connection_string

  # PostgreSQL backend
  database_host     = module.database.endpoint
  database_name     = "unleash"
  database_username = "unleash"

  tags = local.common_tags

  depends_on = [module.kubernetes, module.database]
}

# -----------------------------------------------------------------------------
# Data Sources
# -----------------------------------------------------------------------------

data "aws_acm_certificate" "emea" {
  domain      = "*.emea.knowledgecatalyst.io"
  statuses    = ["ISSUED"]
  most_recent = true
}

data "aws_caller_identity" "current" {}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

output "region" {
  description = "AWS region"
  value       = local.aws_region
}

output "vpc_id" {
  description = "VPC ID"
  value       = module.networking.vpc_id
}

output "eks_cluster_name" {
  description = "EKS cluster name"
  value       = module.kubernetes.cluster_name
}

output "eks_cluster_endpoint" {
  description = "EKS cluster endpoint"
  value       = module.kubernetes.cluster_endpoint
  sensitive   = true
}

output "database_endpoint" {
  description = "RDS endpoint"
  value       = module.database.endpoint
  sensitive   = true
}

output "kafka_bootstrap_brokers" {
  description = "MSK bootstrap brokers"
  value       = module.messaging.kafka_bootstrap_brokers
  sensitive   = true
}

output "alb_dns_name" {
  description = "ALB DNS name"
  value       = module.frontend.alb_dns_name
}

output "monitoring_urls" {
  description = "Monitoring URLs"
  value = {
    grafana     = "https://grafana.emea.knowledgecatalyst.io"
    prometheus  = "https://prometheus.emea.knowledgecatalyst.io"
    alertmanager = "https://alertmanager.emea.knowledgecatalyst.io"
  }
}
