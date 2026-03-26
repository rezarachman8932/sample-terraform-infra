################################################################################
# Knowledge Catalyst - Secrets Module Variables
################################################################################

variable "project_name" {
  description = "Project name"
  type        = string
  default     = "kc"
}

variable "environment" {
  description = "Environment (dev, staging, production)"
  type        = string
}

variable "region_code" {
  description = "Region code (apac, emea, americas)"
  type        = string
}

variable "aws_region" {
  description = "AWS region"
  type        = string
}

################################################################################
# Network Configuration
################################################################################

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs"
  type        = list(string)
}

################################################################################
# DR Configuration
################################################################################

variable "dr_region" {
  description = "Disaster recovery region for secret replication"
  type        = string
  default     = ""
}

variable "dr_kms_key_arn" {
  description = "KMS key ARN in DR region for secret encryption"
  type        = string
  default     = null
}

variable "multi_region_kms" {
  description = "Enable multi-region KMS key"
  type        = bool
  default     = false
}

################################################################################
# IAM Configuration
################################################################################

variable "ecs_task_role_arns" {
  description = "ECS task role ARNs that need secret access"
  type        = list(string)
  default     = []
}

variable "k8s_service_account_role_arns" {
  description = "Kubernetes service account IAM role ARNs"
  type        = list(string)
  default     = []
}

################################################################################
# Kubernetes Configuration
################################################################################

variable "oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA"
  type        = string
  default     = ""
}

variable "oidc_provider" {
  description = "OIDC provider URL (without https://)"
  type        = string
  default     = ""
}

variable "kubernetes_host" {
  description = "Kubernetes API server host"
  type        = string
  default     = ""
}

variable "storage_class" {
  description = "Kubernetes storage class for Vault"
  type        = string
  default     = "gp3"
}

################################################################################
# Database Credentials
################################################################################

variable "database_credentials" {
  description = "Database master credentials"
  type = object({
    username           = string
    password           = string
    host               = string
    dbname             = string
    cluster_identifier = string
  })
  sensitive = true
  default = {
    username           = "admin"
    password           = ""
    host               = ""
    dbname             = "kc"
    cluster_identifier = ""
  }
}

################################################################################
# Kafka Credentials
################################################################################

variable "kafka_credentials" {
  description = "Kafka SCRAM credentials"
  type = object({
    username = string
    password = string
  })
  sensitive = true
  default = {
    username = "kafka-admin"
    password = ""
  }
}

################################################################################
# API Keys
################################################################################

variable "api_keys" {
  description = "API keys and tokens"
  type = object({
    jwt_secret             = string
    api_gateway_key        = string
    webhook_signing_secret = string
    encryption_key         = string
  })
  sensitive = true
  default = {
    jwt_secret             = ""
    api_gateway_key        = ""
    webhook_signing_secret = ""
    encryption_key         = ""
  }
}

################################################################################
# Integration Secrets
################################################################################

variable "integration_secrets" {
  description = "Third-party integration credentials"
  type        = map(map(string))
  sensitive   = true
  default     = {}
}

################################################################################
# Tenant Secrets
################################################################################

variable "tenant_secrets" {
  description = "Tenant-specific secrets"
  type        = map(map(string))
  sensitive   = true
  default     = {}
}

################################################################################
# Secret Rotation
################################################################################

variable "enable_secret_rotation" {
  description = "Enable automatic secret rotation"
  type        = bool
  default     = true
}

variable "rotation_days" {
  description = "Number of days between automatic secret rotations"
  type        = number
  default     = 30
}

################################################################################
# HashiCorp Vault Configuration
################################################################################

variable "deploy_vault" {
  description = "Deploy HashiCorp Vault on Kubernetes"
  type        = bool
  default     = false
}

variable "configure_vault" {
  description = "Configure Vault after deployment"
  type        = bool
  default     = false
}

variable "vault_version" {
  description = "Vault Docker image version"
  type        = string
  default     = "1.15.4"
}

variable "vault_helm_version" {
  description = "Vault Helm chart version"
  type        = string
  default     = "0.27.0"
}

variable "vault_tls_cert" {
  description = "Vault TLS certificate"
  type        = string
  sensitive   = true
  default     = ""
}

variable "vault_tls_key" {
  description = "Vault TLS private key"
  type        = string
  sensitive   = true
  default     = ""
}

variable "vault_tls_ca" {
  description = "Vault TLS CA certificate"
  type        = string
  sensitive   = true
  default     = ""
}

################################################################################
# External Secrets Operator
################################################################################

variable "deploy_external_secrets" {
  description = "Deploy External Secrets Operator"
  type        = bool
  default     = true
}

variable "external_secrets_version" {
  description = "External Secrets Operator Helm chart version"
  type        = string
  default     = "0.9.11"
}

################################################################################
# Tags
################################################################################

variable "tags" {
  description = "Resource tags"
  type        = map(string)
  default     = {}
}
