# =============================================================================
# Knowledge Catalyst - Development Environment
# =============================================================================
# Region: ap-southeast-1 (Singapore)
# Cost-optimized single-AZ deployment for development and testing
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
  environment = "dev"
  region_code = "apac"
  aws_region  = "ap-southeast-1"

  availability_zones = ["ap-southeast-1a", "ap-southeast-1b"]

  name_prefix = "kc-${local.environment}"

  common_tags = {
    Environment = local.environment
    Region      = local.region_code
    Project     = "knowledge-catalyst"
    ManagedBy   = "terraform"
    Owner       = "platform-team"
    CostCenter  = "development"
  }

  vpc_cidr = "10.10.0.0/16"

  # Minimal node pools for development
  node_pools = {
    system = {
      instance_types = ["t3.medium"]
      min_size       = 1
      max_size       = 2
      desired_size   = 1
      labels = {
        "node-type" = "system"
      }
      taints = []
    }
    application = {
      instance_types = ["t3.large", "t3a.large"]
      min_size       = 1
      max_size       = 5
      desired_size   = 2
      labels = {
        "node-type" = "application"
      }
      taints = []
    }
  }

  # Minimal database for dev
  database_config = {
    instance_class          = "db.t3.medium"
    allocated_storage       = 50
    max_allocated_storage   = 200
    multi_az                = false
    backup_retention_period = 7
    read_replica_count      = 0
    performance_insights    = false
  }

  # Single-node Kafka for dev
  kafka_config = {
    broker_count    = 1
    instance_type   = "kafka.t3.small"
    ebs_volume_size = 100
    kafka_version   = "3.6.0"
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

  # Cost-optimized: single NAT gateway
  enable_nat_gateway     = true
  single_nat_gateway     = true
  enable_vpn_gateway     = false
  enable_transit_gateway = false

  # Minimal VPC endpoints
  enable_vpc_endpoints = true
  vpc_endpoints = [
    "s3",
    "ecr.api",
    "ecr.dkr",
    "eks",
    "logs"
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

  # Basic WAF for dev
  enable_waf              = true
  waf_rate_limit          = 1000
  waf_block_ip_reputation = true
  waf_block_bad_inputs    = true
  enable_geo_blocking     = false

  # No Shield Advanced for dev (cost)
  enable_shield_advanced = false

  # KMS configuration
  kms_key_rotation       = true
  kms_deletion_window    = 7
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

  # Essential add-ons only
  enable_cluster_autoscaler = true
  enable_metrics_server     = true
  enable_aws_load_balancer  = true
  enable_external_dns       = false
  enable_cert_manager       = true
  enable_ingress_nginx      = true

  enable_irsa = true

  # Encryption
  cluster_encryption_config = {
    provider_key_arn = module.security.kms_key_arn
    resources        = ["secrets"]
  }

  # Minimal logging for dev
  cluster_enabled_log_types = ["api", "audit"]
  log_retention_days        = 14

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
  skip_final_snapshot       = true
  delete_automated_backups  = true

  read_replica_count = 0

  performance_insights_enabled = false

  monitoring_interval = 0

  enable_cross_region_replica = false

  security_group_ids = [module.security.database_security_group_id]

  parameter_group_family = "postgres16"
  parameters = {
    "shared_preload_libraries" = "pg_stat_statements"
    "row_security"             = "on"
    "max_connections"          = "100"
  }

  enable_s3_export = false

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Messaging Module (Simplified for dev)
# -----------------------------------------------------------------------------

module "messaging" {
  source = "../../modules/messaging"

  environment = local.environment
  region_code = local.region_code
  vpc_id      = module.networking.vpc_id
  subnet_ids  = module.networking.private_subnet_ids

  # Single-node Kafka for dev
  kafka_version          = local.kafka_config.kafka_version
  number_of_broker_nodes = local.kafka_config.broker_count
  broker_instance_type   = local.kafka_config.instance_type
  ebs_volume_size        = local.kafka_config.ebs_volume_size

  encryption_in_transit = "TLS"
  encryption_at_rest    = true
  kms_key_arn           = module.security.kms_key_arn

  client_authentication = {
    sasl = { iam = true }
    tls  = false
  }

  kafka_configuration = {
    "auto.create.topics.enable"  = "true"
    "default.replication.factor" = "1"
    "min.insync.replicas"        = "1"
    "num.partitions"             = "3"
    "log.retention.hours"        = "24"
  }

  # Single-node RabbitMQ for dev
  enable_rabbitmq          = true
  rabbitmq_instance_type   = "mq.t3.micro"
  rabbitmq_deployment_mode = "SINGLE_INSTANCE"
  rabbitmq_engine_version  = "3.11.20"

  kafka_security_group_ids    = [module.security.kafka_security_group_id]
  rabbitmq_security_group_ids = [module.security.rabbitmq_security_group_id]

  enable_cloudwatch_logs = true
  log_retention_days     = 7

  tags = local.common_tags

  depends_on = [module.networking, module.security]
}

# -----------------------------------------------------------------------------
# Monitoring Module (Minimal)
# -----------------------------------------------------------------------------

module "monitoring" {
  source = "../../modules/monitoring"

  environment  = local.environment
  region_code  = local.region_code
  cluster_name = module.kubernetes.cluster_name
  vpc_id       = module.networking.vpc_id

  prometheus_retention_days = 7
  prometheus_storage_size   = "20Gi"
  prometheus_replicas       = 1

  grafana_replicas       = 1
  grafana_admin_password = ""

  alertmanager_replicas = 1
  alert_channels = {
    slack = {
      critical = "#alerts-dev"
      warning  = "#alerts-dev"
    }
    pagerduty = {
      enabled = false
    }
  }

  enable_container_insights = false
  enable_xray               = false

  custom_dashboards = [
    "kubernetes-overview",
    "postgresql-performance"
  ]

  tags = local.common_tags

  depends_on = [module.kubernetes]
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
