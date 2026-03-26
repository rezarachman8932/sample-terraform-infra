# =============================================================================
# Knowledge Catalyst - Staging Environment
# =============================================================================
# Region: ap-southeast-1 (Singapore)
# Production-like configuration at reduced scale for pre-release testing
# Multi-AZ deployment to validate HA configurations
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
  environment = "staging"
  region_code = "apac"
  aws_region  = "ap-southeast-1"

  availability_zones = ["ap-southeast-1a", "ap-southeast-1b", "ap-southeast-1c"]

  name_prefix = "kc-${local.environment}"

  common_tags = {
    Environment = local.environment
    Region      = local.region_code
    Project     = "knowledge-catalyst"
    ManagedBy   = "terraform"
    Owner       = "platform-team"
    CostCenter  = "staging"
  }

  vpc_cidr = "10.20.0.0/16"

  # Production-like node pools at reduced scale
  node_pools = {
    system = {
      instance_types = ["m6i.medium", "m5.medium"]
      min_size       = 2
      max_size       = 3
      desired_size   = 2
      labels = {
        "node-type" = "system"
      }
      taints = []
    }
    application = {
      instance_types = ["m6i.large", "m5.large"]
      min_size       = 2
      max_size       = 10
      desired_size   = 3
      labels = {
        "node-type" = "application"
      }
      taints = []
    }
    kafka = {
      instance_types = ["r6i.large", "r5.large"]
      min_size       = 3
      max_size       = 3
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
      instance_types = ["c6i.large", "c5.large"]
      min_size       = 1
      max_size       = 5
      desired_size   = 2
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

  # Production-like database at reduced capacity
  database_config = {
    instance_class          = "db.r6g.large"
    allocated_storage       = 100
    max_allocated_storage   = 500
    multi_az                = true
    backup_retention_period = 14
    read_replica_count      = 1
    performance_insights    = true
  }

  # 3-broker Kafka cluster for HA testing
  kafka_config = {
    broker_count    = 3
    instance_type   = "kafka.m5.large"
    ebs_volume_size = 200
    kafka_version   = "3.6.0"
  }

  data_retention = {
    audit_logs_days       = 30
    application_logs_days = 14
    metrics_days          = 30
    backups_days          = 14
  }
}

# -----------------------------------------------------------------------------
# Networking Module
# -----------------------------------------------------------------------------

module "networking" {
  source = "../../modules/networking"

  environment        = local.environment
  region_code        = local.region_code
  vpc_cidr           = local.vpc_cidr
  availability_zones = local.availability_zones

  # Multi-AZ NAT for HA testing
  enable_nat_gateway     = true
  single_nat_gateway     = false
  enable_vpn_gateway     = false
  enable_transit_gateway = false

  enable_vpc_endpoints = true
  vpc_endpoints = [
    "s3",
    "ecr.api",
    "ecr.dkr",
    "eks",
    "logs",
    "kms",
    "secretsmanager"
  ]

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Security Module
# -----------------------------------------------------------------------------

module "security" {
  source = "../../modules/security"

  environment = local.environment
  region_code = local.region_code
  vpc_id      = module.networking.vpc_id

  enable_waf              = true
  waf_rate_limit          = 1500
  waf_block_ip_reputation = true
  waf_block_bad_inputs    = true
  enable_geo_blocking     = false

  enable_shield_advanced = false

  kms_key_rotation       = true
  kms_deletion_window    = 14
  enable_key_replication = false

  allowed_cidr_blocks = [local.vpc_cidr]

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Kubernetes Module
# -----------------------------------------------------------------------------

module "kubernetes" {
  source = "../../modules/kubernetes"

  environment        = local.environment
  region_code        = local.region_code
  cluster_name       = "${local.name_prefix}-eks"
  kubernetes_version = "1.29"

  vpc_id     = module.networking.vpc_id
  subnet_ids = module.networking.private_subnet_ids

  node_pools = local.node_pools

  enable_cluster_autoscaler = true
  enable_metrics_server     = true
  enable_aws_load_balancer  = true
  enable_external_dns       = true
  enable_cert_manager       = true
  enable_ingress_nginx      = true

  enable_irsa = true

  cluster_encryption_config = {
    provider_key_arn = module.security.kms_key_arn
    resources        = ["secrets"]
  }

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
# Database Module
# -----------------------------------------------------------------------------

module "database" {
  source = "../../modules/database"

  environment = local.environment
  region_code = local.region_code
  vpc_id      = module.networking.vpc_id
  subnet_ids  = module.networking.database_subnet_ids

  engine_version        = "16.1"
  instance_class        = local.database_config.instance_class
  allocated_storage     = local.database_config.allocated_storage
  max_allocated_storage = local.database_config.max_allocated_storage
  multi_az              = local.database_config.multi_az
  storage_encrypted     = true
  kms_key_id            = module.security.kms_key_arn

  backup_retention_period   = local.database_config.backup_retention_period
  backup_window             = "03:00-04:00"
  maintenance_window        = "sun:04:00-sun:05:00"
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.name_prefix}-final-snapshot"
  delete_automated_backups  = false

  read_replica_count = local.database_config.read_replica_count

  performance_insights_enabled          = local.database_config.performance_insights
  performance_insights_retention_period = 7
  performance_insights_kms_key_id       = module.security.kms_key_arn

  monitoring_interval = 60
  monitoring_role_arn = module.security.rds_monitoring_role_arn

  enable_cross_region_replica = false

  security_group_ids = [module.security.database_security_group_id]

  parameter_group_family = "postgres16"
  parameters = {
    "shared_preload_libraries"   = "pg_stat_statements,pgaudit"
    "log_statement"              = "ddl"
    "log_min_duration_statement" = "1000"
    "pgaudit.log"                = "ddl,role,write"
    "row_security"               = "on"
    "max_connections"            = "300"
    "shared_buffers"             = "{DBInstanceClassMemory/4}"
  }

  enable_s3_export = true
  s3_export_bucket = "${local.name_prefix}-data-exports"

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Messaging Module
# -----------------------------------------------------------------------------

module "messaging" {
  source = "../../modules/messaging"

  environment = local.environment
  region_code = local.region_code
  vpc_id      = module.networking.vpc_id
  subnet_ids  = module.networking.private_subnet_ids

  kafka_version          = local.kafka_config.kafka_version
  number_of_broker_nodes = local.kafka_config.broker_count
  broker_instance_type   = local.kafka_config.instance_type
  ebs_volume_size        = local.kafka_config.ebs_volume_size

  encryption_in_transit = "TLS"
  encryption_at_rest    = true
  kms_key_arn           = module.security.kms_key_arn

  client_authentication = {
    sasl = { iam = true }
    tls  = true
  }

  kafka_configuration = {
    "auto.create.topics.enable"      = "false"
    "default.replication.factor"     = "3"
    "min.insync.replicas"            = "2"
    "num.partitions"                 = "6"
    "log.retention.hours"            = "72"
    "log.retention.bytes"            = "-1"
    "unclean.leader.election.enable" = "false"
  }

  enable_rabbitmq          = true
  rabbitmq_instance_type   = "mq.m5.large"
  rabbitmq_deployment_mode = "CLUSTER_MULTI_AZ"
  rabbitmq_engine_version  = "3.11.20"

  kafka_security_group_ids    = [module.security.kafka_security_group_id]
  rabbitmq_security_group_ids = [module.security.rabbitmq_security_group_id]

  enable_cloudwatch_logs = true
  log_retention_days     = local.data_retention.application_logs_days

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Monitoring Module
# -----------------------------------------------------------------------------

module "monitoring" {
  source = "../../modules/monitoring"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name
  vpc_id       = module.networking.vpc_id

  prometheus_retention_days = local.data_retention.metrics_days
  prometheus_storage_size   = "50Gi"
  prometheus_replicas       = 2

  grafana_replicas       = 2
  grafana_admin_password = ""

  alertmanager_replicas = 2
  alert_channels = {
    slack = {
      critical = "#alerts-staging"
      warning  = "#alerts-staging"
    }
    pagerduty = {
      enabled = false
    }
  }

  enable_container_insights = true
  enable_xray               = true

  custom_dashboards = [
    "kubernetes-overview",
    "postgresql-performance",
    "kafka-monitoring",
    "nginx-ingress",
    "tenant-usage"
  ]

  tags = local.common_tags

  depends_on = [module.kubernetes]
}

# -----------------------------------------------------------------------------
# Frontend Module
# -----------------------------------------------------------------------------

module "frontend" {
  source = "../../modules/frontend"

  environment = local.environment
  region_code = local.region_code
  vpc_id      = module.networking.vpc_id
  subnet_ids  = module.networking.public_subnet_ids

  enable_ecs        = true
  ecs_cluster_name  = "${local.name_prefix}-frontend"
  ecs_desired_count = 2
  ecs_cpu           = 512
  ecs_memory        = 1024

  enable_alb              = true
  alb_internal            = false
  alb_ssl_policy          = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  alb_certificate_arn     = data.aws_acm_certificate.staging.arn
  alb_access_logs_enabled = true
  alb_access_logs_bucket  = "${local.name_prefix}-alb-logs"

  health_check_path     = "/api/health"
  health_check_interval = 30

  autoscaling_min_capacity       = 2
  autoscaling_max_capacity       = 8
  autoscaling_target_cpu         = 70
  autoscaling_scale_in_cooldown  = 300
  autoscaling_scale_out_cooldown = 60

  security_group_ids = [module.security.frontend_security_group_id]
  waf_acl_arn        = module.security.waf_acl_arn

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Secrets Module
# -----------------------------------------------------------------------------

module "secrets" {
  source = "../../modules/secrets"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name
  vpc_id       = module.networking.vpc_id

  vault_replicas    = 2
  vault_storage     = "50Gi"
  vault_auto_unseal = true
  vault_kms_key_arn = module.security.kms_key_arn

  enable_kubernetes_auth = true
  oidc_provider_arn      = module.kubernetes.oidc_provider_arn
  oidc_provider_url      = module.kubernetes.oidc_provider_url

  enable_audit_logging = true
  audit_log_path       = "s3://${local.name_prefix}-audit-logs/vault/"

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
  source = "../../modules/feature-flags"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name

  unleash_replicas     = 2
  unleash_database_url = module.database.connection_string

  database_host     = module.database.endpoint
  database_name     = "unleash"
  database_username = "unleash"

  tags = local.common_tags

  depends_on = [module.kubernetes, module.database]
}

# -----------------------------------------------------------------------------
# Data Sources
# -----------------------------------------------------------------------------

data "aws_acm_certificate" "staging" {
  domain      = "*.staging.knowledgecatalyst.io"
  statuses    = ["ISSUED"]
  most_recent = true
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

output "region" {
  value = local.aws_region
}

output "vpc_id" {
  value = module.networking.vpc_id
}

output "eks_cluster_name" {
  value = module.kubernetes.cluster_name
}

output "eks_cluster_endpoint" {
  value     = module.kubernetes.cluster_endpoint
  sensitive = true
}

output "database_endpoint" {
  value     = module.database.endpoint
  sensitive = true
}

output "kafka_bootstrap_brokers" {
  value     = module.messaging.kafka_bootstrap_brokers
  sensitive = true
}

output "alb_dns_name" {
  value = module.frontend.alb_dns_name
}

output "monitoring_urls" {
  value = {
    grafana      = "https://grafana.staging.knowledgecatalyst.io"
    prometheus   = "https://prometheus.staging.knowledgecatalyst.io"
    alertmanager = "https://alertmanager.staging.knowledgecatalyst.io"
  }
}
