# =============================================================================
# Production Environment - APAC Region (Singapore)
# Knowledge Catalyst - Multi-Tenant Digital Trust Platform
# =============================================================================
# This configuration deploys the complete production infrastructure for the
# APAC region, serving clients in Singapore, Indonesia, Japan, Australia, etc.
# =============================================================================

terraform {
  required_version = ">= 1.6.0"

  backend "s3" {
    bucket         = "kc-terraform-state-apac"
    key            = "production/apac/terraform.tfstate"
    region         = "ap-southeast-1"
    dynamodb_table = "kc-terraform-locks-apac"
    encrypt        = true
  }
}

# -----------------------------------------------------------------------------
# Provider Configuration
# -----------------------------------------------------------------------------

provider "aws" {
  region = "ap-southeast-1"

  default_tags {
    tags = {
      Project     = "knowledge-catalyst"
      Environment = "production"
      Region      = "apac"
      ManagedBy   = "terraform"
      Owner       = "platform-team"
      CostCenter  = "engineering"
      Compliance  = "iso27001,pdpa,uu-pdp"
    }
  }
}

# Provider for Tokyo (disaster recovery)
provider "aws" {
  alias  = "tokyo"
  region = "ap-northeast-1"

  default_tags {
    tags = {
      Project     = "knowledge-catalyst"
      Environment = "production"
      Region      = "apac-dr"
      ManagedBy   = "terraform"
    }
  }
}

# Provider for us-east-1 (CloudFront certificates)
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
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
  region_code = "apac"
  aws_region  = "ap-southeast-1"

  # Network configuration
  vpc_cidr = "10.0.0.0/16"
  azs      = ["ap-southeast-1a", "ap-southeast-1b", "ap-southeast-1c"]

  # Tenant tiers
  tenant_tiers = {
    standard = {
      isolation_level = "row_level_security"
      max_users       = 1000
      sla_uptime      = 99.5
    }
    premium = {
      isolation_level = "schema"
      max_users       = 10000
      sla_uptime      = 99.9
    }
    enterprise = {
      isolation_level = "database"
      max_users       = 100000
      sla_uptime      = 99.95
    }
    regulated = {
      isolation_level = "cluster"
      max_users       = 1000000
      sla_uptime      = 99.99
    }
  }

  # Common tags
  common_tags = {
    Project     = "knowledge-catalyst"
    Environment = local.environment
    Region      = local.region_code
    ManagedBy   = "terraform"
    Compliance  = "iso27001,pdpa,uu-pdp"
  }
}

# -----------------------------------------------------------------------------
# Data Sources
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# -----------------------------------------------------------------------------
# Networking Module
# -----------------------------------------------------------------------------

module "networking" {
  source = "../../../modules/networking"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_cidr           = local.vpc_cidr
  availability_zones = local.azs

  # Enable high availability for production
  enable_nat_gateway_per_az = true
  enable_vpn_gateway        = false
  enable_transit_gateway    = true

  # VPC Endpoints for private connectivity
  enable_vpc_endpoints = true
  vpc_endpoint_services = [
    "s3",
    "ecr.api",
    "ecr.dkr",
    "secretsmanager",
    "kms",
    "logs",
    "monitoring",
    "sts"
  ]

  # Flow logs
  enable_flow_logs       = true
  flow_logs_retention_days = 90

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Security Module
# -----------------------------------------------------------------------------

module "security" {
  source = "../../../modules/security"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id = module.networking.vpc_id

  # WAF configuration
  enable_waf             = true
  waf_rate_limit         = 2000
  waf_blocked_countries  = [] # No geo-blocking for APAC
  waf_allowed_ip_ranges  = var.allowed_ip_ranges

  # Shield Advanced for DDoS protection
  enable_shield_advanced = true

  # Security groups
  alb_security_group_ingress_cidrs = ["0.0.0.0/0"]
  
  # KMS
  enable_kms_key_rotation = true
  kms_deletion_window     = 30

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Kubernetes Module
# -----------------------------------------------------------------------------

module "kubernetes" {
  source = "../../../modules/kubernetes"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id             = module.networking.vpc_id
  private_subnet_ids = module.networking.private_subnet_ids

  kubernetes_version = "1.29"

  # Cluster configuration
  cluster_endpoint_private_access = true
  cluster_endpoint_public_access  = true
  cluster_endpoint_public_access_cidrs = var.allowed_ip_ranges

  # Node pools for production
  node_pools = {
    system = {
      instance_types = ["m6i.xlarge"]
      min_size       = 2
      max_size       = 4
      desired_size   = 3
      disk_size      = 100
      labels = {
        "node-type" = "system"
      }
      taints = []
    }
    application = {
      instance_types = ["m6i.2xlarge"]
      min_size       = 3
      max_size       = 30
      desired_size   = 6
      disk_size      = 200
      labels = {
        "node-type" = "application"
      }
      taints = []
    }
    kafka = {
      instance_types = ["r6i.2xlarge"]
      min_size       = 3
      max_size       = 9
      desired_size   = 3
      disk_size      = 500
      labels = {
        "node-type"  = "kafka"
        "workload"   = "messaging"
      }
      taints = [{
        key    = "dedicated"
        value  = "kafka"
        effect = "NO_SCHEDULE"
      }]
    }
    workflow = {
      instance_types = ["c6i.2xlarge"]
      min_size       = 2
      max_size       = 15
      desired_size   = 3
      disk_size      = 100
      labels = {
        "node-type" = "workflow"
        "workload"  = "n8n"
      }
      taints = [{
        key    = "dedicated"
        value  = "workflow"
        effect = "NO_SCHEDULE"
      }]
    }
  }

  # Add-ons
  enable_cluster_autoscaler = true
  enable_metrics_server     = true
  enable_aws_load_balancer_controller = true

  # Encryption
  kms_key_arn = module.security.kms_key_arn

  # Logging
  enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Database Module
# -----------------------------------------------------------------------------

module "database" {
  source = "../../../modules/database"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id                = module.networking.vpc_id
  database_subnet_ids   = module.networking.database_subnet_ids
  allowed_security_groups = [module.security.application_security_group_id]

  # PostgreSQL configuration
  postgres_config = {
    engine_version     = "16"
    instance_class     = "db.r6g.2xlarge"
    allocated_storage  = 500
    max_allocated_storage = 2000
    multi_az           = true
    storage_encrypted  = true
    deletion_protection = true
    
    # Performance
    iops               = 12000
    storage_type       = "io1"
    
    # Backup
    backup_retention_period = 35
    backup_window          = "03:00-04:00"
    maintenance_window     = "Mon:04:00-Mon:05:00"
    
    # Monitoring
    performance_insights_enabled = true
    performance_insights_retention_period = 7
    monitoring_interval = 60
    
    # Parameters
    parameter_group_family = "postgres16"
    parameters = {
      "shared_buffers"       = "{DBInstanceClassMemory/4}"
      "effective_cache_size" = "{DBInstanceClassMemory*3/4}"
      "work_mem"             = "256MB"
      "maintenance_work_mem" = "2GB"
      "max_connections"      = "500"
      "log_statement"        = "ddl"
      "log_min_duration_statement" = "1000"
      "row_security"         = "on"
    }
  }

  # Read replicas for production
  create_read_replicas = true
  read_replica_count   = 2

  # S3 buckets
  s3_config = {
    versioning_enabled = true
    lifecycle_rules = {
      transition_to_ia_days     = 30
      transition_to_glacier_days = 90
      expiration_days           = 365
    }
  }

  # KMS encryption
  kms_key_arn = module.security.kms_key_arn

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Messaging Module
# -----------------------------------------------------------------------------

module "messaging" {
  source = "../../../modules/messaging"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id              = module.networking.vpc_id
  kafka_subnet_ids    = module.networking.kafka_subnet_ids
  allowed_security_groups = [module.security.application_security_group_id]

  # MSK Kafka configuration
  kafka_config = {
    kafka_version = "3.6.0"
    broker_count  = 3
    instance_type = "kafka.m5.2xlarge"
    ebs_volume_size = 1000
    
    # Encryption
    encryption_in_transit = "TLS"
    encryption_at_rest    = true
    
    # Authentication
    client_authentication = {
      sasl_scram = true
      sasl_iam   = true
    }
    
    # Configuration
    auto_create_topics = false
    default_replication_factor = 3
    min_insync_replicas = 2
    log_retention_hours = 168
    
    # Monitoring
    enhanced_monitoring = "PER_TOPIC_PER_PARTITION"
    prometheus_jmx_exporter = true
    prometheus_node_exporter = true
  }

  # RabbitMQ configuration
  rabbitmq_config = {
    engine_version = "3.12"
    instance_type  = "mq.m5.large"
    deployment_mode = "CLUSTER_MULTI_AZ"
    
    # High availability
    maintenance_window = "Mon:05:00-Mon:06:00"
  }

  # KMS encryption
  kms_key_arn = module.security.kms_key_arn

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Monitoring Module
# -----------------------------------------------------------------------------

module "monitoring" {
  source = "../../../modules/monitoring"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  eks_cluster_name = module.kubernetes.cluster_name
  vpc_id           = module.networking.vpc_id

  # Prometheus
  prometheus_config = {
    retention_days = 90
    storage_size   = "100Gi"
    replicas       = 2
  }

  # Grafana
  grafana_config = {
    storage_size = "20Gi"
    replicas     = 2
    ingress_enabled = true
    ingress_host    = "grafana.apac.knowledgecatalyst.io"
  }

  # AlertManager
  alertmanager_config = {
    replicas = 3
    storage_size = "10Gi"
    
    slack_webhook_url = var.slack_webhook_url
    slack_channel_critical = "#alerts-critical"
    slack_channel_warning  = "#alerts-warning"
    
    pagerduty_service_key = var.pagerduty_service_key
  }

  # CloudWatch
  cloudwatch_config = {
    log_retention_days = 90
    enable_container_insights = true
  }

  # X-Ray tracing
  enable_xray = true

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Frontend Module
# -----------------------------------------------------------------------------

module "frontend" {
  source = "../../../modules/frontend"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id             = module.networking.vpc_id
  public_subnet_ids  = module.networking.public_subnet_ids
  private_subnet_ids = module.networking.private_subnet_ids

  # ECS configuration for SSR
  ecs_config = {
    cpu    = 1024
    memory = 2048
    desired_count = 3
    min_capacity  = 2
    max_capacity  = 20
    
    container_port = 3000
    health_check_path = "/health"
  }

  # ALB configuration
  alb_config = {
    internal = false
    idle_timeout = 60
    
    health_check = {
      path                = "/health"
      healthy_threshold   = 2
      unhealthy_threshold = 3
      timeout             = 5
      interval            = 10
    }
  }

  # Certificate
  acm_certificate_arn = var.acm_certificate_arn

  # Security
  security_group_ids = [module.security.alb_security_group_id]
  waf_web_acl_arn    = module.security.waf_web_acl_arn

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Secrets Module
# -----------------------------------------------------------------------------

module "secrets" {
  source = "../../../modules/secrets"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id             = module.networking.vpc_id
  private_subnet_ids = module.networking.private_subnet_ids

  # Vault configuration
  vault_config = {
    ha_enabled    = true
    replicas      = 3
    storage_size  = "50Gi"
    
    auto_unseal = {
      enabled = true
      kms_key_id = module.security.vault_unseal_key_id
    }
    
    audit_logging = true
  }

  # AWS Secrets Manager integration
  enable_aws_secrets_manager = true
  secrets_rotation_days      = 30

  # KMS
  kms_key_arn = module.security.kms_key_arn

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Feature Flags Module
# -----------------------------------------------------------------------------

module "feature_flags" {
  source = "../../../modules/feature-flags"

  project_name = "knowledge-catalyst"
  environment  = local.environment
  region_code  = local.region_code

  vpc_id             = module.networking.vpc_id
  private_subnet_ids = module.networking.private_subnet_ids

  # Unleash configuration
  unleash_config = {
    replicas     = 2
    storage_size = "20Gi"
    
    database_host = module.database.postgres_endpoint
    database_name = "unleash"
  }

  # PostgreSQL connection
  database_credentials_secret_arn = module.database.credentials_secret_arn

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------

variable "allowed_ip_ranges" {
  description = "List of allowed IP ranges for cluster access"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "slack_webhook_url" {
  description = "Slack webhook URL for alerts"
  type        = string
  sensitive   = true
}

variable "pagerduty_service_key" {
  description = "PagerDuty service key for critical alerts"
  type        = string
  sensitive   = true
}

variable "acm_certificate_arn" {
  description = "ARN of the ACM certificate for the ALB"
  type        = string
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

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
}

output "postgres_endpoint" {
  description = "PostgreSQL endpoint"
  value       = module.database.postgres_endpoint
}

output "postgres_read_replica_endpoints" {
  description = "PostgreSQL read replica endpoints"
  value       = module.database.read_replica_endpoints
}

output "kafka_bootstrap_brokers" {
  description = "Kafka bootstrap brokers"
  value       = module.messaging.kafka_bootstrap_brokers
  sensitive   = true
}

output "rabbitmq_endpoint" {
  description = "RabbitMQ endpoint"
  value       = module.messaging.rabbitmq_endpoint
}

output "alb_dns_name" {
  description = "ALB DNS name"
  value       = module.frontend.alb_dns_name
}

output "grafana_url" {
  description = "Grafana dashboard URL"
  value       = "https://grafana.apac.knowledgecatalyst.io"
}

output "vault_endpoint" {
  description = "Vault endpoint"
  value       = module.secrets.vault_endpoint
}
