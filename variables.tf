# =============================================================================
# Global Variables - Knowledge Catalyst Infrastructure
# =============================================================================
# Multi-tenant, multi-region, multi-cloud configuration
# Supports 1,300+ institutional clients across 10+ countries
# =============================================================================

# -----------------------------------------------------------------------------
# Core Configuration
# -----------------------------------------------------------------------------
variable "project_name" {
  description = "Project identifier"
  type        = string
  default     = "knowledge-catalyst"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  validation {
    condition     = contains(["dev", "staging", "production"], var.environment)
    error_message = "Environment must be dev, staging, or production."
  }
}

variable "region_code" {
  description = "Region code for deployment"
  type        = string
  validation {
    condition     = contains(["apac", "emea", "americas"], var.region_code)
    error_message = "Region must be apac, emea, or americas."
  }
}

# -----------------------------------------------------------------------------
# Multi-Cloud Provider Configuration
# -----------------------------------------------------------------------------
variable "cloud_providers" {
  description = "Cloud providers configuration"
  type = map(object({
    enabled        = bool
    primary_region = string
    dr_region      = string
    account_id     = string
  }))
  default = {
    aws = {
      enabled        = true
      primary_region = "ap-southeast-1"
      dr_region      = "ap-northeast-1"
      account_id     = ""
    }
    gcp = {
      enabled        = true
      primary_region = "asia-southeast1"
      dr_region      = "asia-northeast1"
      account_id     = ""
    }
    azure = {
      enabled        = false
      primary_region = "southeastasia"
      dr_region      = "japaneast"
      account_id     = ""
    }
  }
}

# -----------------------------------------------------------------------------
# Multi-Region Configuration
# -----------------------------------------------------------------------------
variable "regions" {
  description = "Regional deployment configuration"
  type = map(object({
    aws_region    = string
    gcp_region    = string
    azure_region  = string
    compliance    = list(string)
    data_residency = bool
  }))
  default = {
    apac = {
      aws_region     = "ap-southeast-1"
      gcp_region     = "asia-southeast1"
      azure_region   = "southeastasia"
      compliance     = ["PDPA", "APPI", "UU_PDP"]
      data_residency = true
    }
    emea = {
      aws_region     = "eu-central-1"
      gcp_region     = "europe-west3"
      azure_region   = "germanywestcentral"
      compliance     = ["GDPR", "DORA"]
      data_residency = true
    }
    americas = {
      aws_region     = "us-east-1"
      gcp_region     = "us-east4"
      azure_region   = "eastus"
      compliance     = ["SOX", "CCPA", "HIPAA"]
      data_residency = true
    }
  }
}

# -----------------------------------------------------------------------------
# Multi-Tenant Configuration
# -----------------------------------------------------------------------------
variable "tenant_isolation_level" {
  description = "Default tenant isolation level"
  type        = string
  default     = "L2" # Schema isolation
  validation {
    condition     = contains(["L1", "L2", "L3", "L4"], var.tenant_isolation_level)
    error_message = "Isolation level must be L1, L2, L3, or L4."
  }
}

variable "tenant_tiers" {
  description = "Tenant tier definitions"
  type = map(object({
    isolation_level   = string
    dedicated_db      = bool
    dedicated_cluster = bool
    encryption_key    = bool
    max_users         = number
    sla_uptime        = number
  }))
  default = {
    standard = {
      isolation_level   = "L1"
      dedicated_db      = false
      dedicated_cluster = false
      encryption_key    = false
      max_users         = 1000
      sla_uptime        = 99.5
    }
    premium = {
      isolation_level   = "L2"
      dedicated_db      = false
      dedicated_cluster = false
      encryption_key    = true
      max_users         = 10000
      sla_uptime        = 99.9
    }
    enterprise = {
      isolation_level   = "L3"
      dedicated_db      = true
      dedicated_cluster = false
      encryption_key    = true
      max_users         = 100000
      sla_uptime        = 99.95
    }
    regulated = {
      isolation_level   = "L4"
      dedicated_db      = true
      dedicated_cluster = true
      encryption_key    = true
      max_users         = -1  # Unlimited
      sla_uptime        = 99.99
    }
  }
}

# -----------------------------------------------------------------------------
# Networking Configuration
# -----------------------------------------------------------------------------
variable "vpc_cidr_blocks" {
  description = "VPC CIDR blocks per region"
  type = map(object({
    primary = string
    dr      = string
  }))
  default = {
    apac = {
      primary = "10.0.0.0/16"
      dr      = "10.1.0.0/16"
    }
    emea = {
      primary = "10.2.0.0/16"
      dr      = "10.3.0.0/16"
    }
    americas = {
      primary = "10.4.0.0/16"
      dr      = "10.5.0.0/16"
    }
  }
}

variable "enable_transit_gateway" {
  description = "Enable cross-region transit gateway"
  type        = bool
  default     = true
}

variable "enable_privatelink" {
  description = "Enable PrivateLink for service endpoints"
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# Kubernetes Configuration
# -----------------------------------------------------------------------------
variable "kubernetes_version" {
  description = "Kubernetes version"
  type        = string
  default     = "1.29"
}

variable "kubernetes_node_pools" {
  description = "Node pool configurations"
  type = map(object({
    instance_type = string
    min_size      = number
    max_size      = number
    disk_size_gb  = number
    labels        = map(string)
    taints        = list(object({
      key    = string
      value  = string
      effect = string
    }))
  }))
  default = {
    system = {
      instance_type = "m6i.xlarge"
      min_size      = 2
      max_size      = 4
      disk_size_gb  = 100
      labels        = { "node-type" = "system" }
      taints        = []
    }
    application = {
      instance_type = "m6i.2xlarge"
      min_size      = 3
      max_size      = 20
      disk_size_gb  = 200
      labels        = { "node-type" = "application" }
      taints        = []
    }
    kafka = {
      instance_type = "r6i.2xlarge"
      min_size      = 3
      max_size      = 9
      disk_size_gb  = 500
      labels        = { "node-type" = "kafka" }
      taints = [{
        key    = "dedicated"
        value  = "kafka"
        effect = "NoSchedule"
      }]
    }
    n8n = {
      instance_type = "c6i.2xlarge"
      min_size      = 2
      max_size      = 10
      disk_size_gb  = 100
      labels        = { "node-type" = "workflow" }
      taints = [{
        key    = "dedicated"
        value  = "n8n"
        effect = "NoSchedule"
      }]
    }
  }
}

# -----------------------------------------------------------------------------
# Database Configuration
# -----------------------------------------------------------------------------
variable "postgresql_config" {
  description = "PostgreSQL configuration"
  type = object({
    version         = string
    instance_class  = string
    storage_gb      = number
    multi_az        = bool
    backup_retention = number
    enable_rls      = bool
  })
  default = {
    version          = "16"
    instance_class   = "db.r6g.2xlarge"
    storage_gb       = 500
    multi_az         = true
    backup_retention = 35
    enable_rls       = true
  }
}

variable "mongodb_config" {
  description = "MongoDB Atlas configuration"
  type = object({
    version        = string
    cluster_type   = string
    instance_size  = string
    disk_size_gb   = number
    replication    = number
  })
  default = {
    version        = "7.0"
    cluster_type   = "REPLICASET"
    instance_size  = "M40"
    disk_size_gb   = 200
    replication    = 3
  }
}

# -----------------------------------------------------------------------------
# Messaging Configuration
# -----------------------------------------------------------------------------
variable "kafka_config" {
  description = "Apache Kafka configuration"
  type = object({
    version             = string
    broker_count        = number
    instance_type       = string
    storage_per_broker  = number
    retention_hours     = number
    replication_factor  = number
  })
  default = {
    version             = "3.6.0"
    broker_count        = 3
    instance_type       = "kafka.m5.2xlarge"
    storage_per_broker  = 1000
    retention_hours     = 168
    replication_factor  = 3
  }
}

variable "rabbitmq_config" {
  description = "RabbitMQ configuration"
  type = object({
    version       = string
    instance_type = string
    node_count    = number
  })
  default = {
    version       = "3.12"
    instance_type = "mq.m5.large"
    node_count    = 3
  }
}

# -----------------------------------------------------------------------------
# Security Configuration
# -----------------------------------------------------------------------------
variable "enable_waf" {
  description = "Enable WAF protection"
  type        = bool
  default     = true
}

variable "enable_shield_advanced" {
  description = "Enable AWS Shield Advanced"
  type        = bool
  default     = true
}

variable "encryption_config" {
  description = "Encryption configuration"
  type = object({
    kms_key_rotation    = bool
    at_rest_encryption  = bool
    in_transit_encryption = bool
    envelope_encryption = bool
  })
  default = {
    kms_key_rotation      = true
    at_rest_encryption    = true
    in_transit_encryption = true
    envelope_encryption   = true
  }
}

# -----------------------------------------------------------------------------
# Monitoring Configuration
# -----------------------------------------------------------------------------
variable "monitoring_config" {
  description = "Monitoring and observability configuration"
  type = object({
    enable_prometheus     = bool
    enable_grafana       = bool
    enable_datadog       = bool
    enable_xray          = bool
    retention_days       = number
    alert_channels       = list(string)
  })
  default = {
    enable_prometheus    = true
    enable_grafana      = true
    enable_datadog      = false
    enable_xray         = true
    retention_days      = 90
    alert_channels      = ["slack", "pagerduty", "email"]
  }
}

# -----------------------------------------------------------------------------
# Feature Flags Configuration
# -----------------------------------------------------------------------------
variable "feature_flags_config" {
  description = "Feature flags platform configuration"
  type = object({
    provider         = string
    sdk_key         = string
    enable_analytics = bool
  })
  default = {
    provider         = "unleash"
    sdk_key         = ""
    enable_analytics = true
  }
  sensitive = true
}

# -----------------------------------------------------------------------------
# Tags
# -----------------------------------------------------------------------------
variable "default_tags" {
  description = "Default tags for all resources"
  type        = map(string)
  default = {
    Project     = "knowledge-catalyst"
    ManagedBy   = "terraform"
    Owner       = "platform-team"
    CostCenter  = "infrastructure"
    Compliance  = "iso27001"
  }
}
