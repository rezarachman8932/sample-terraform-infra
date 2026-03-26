################################################################################
# Knowledge Catalyst - Feature Flags Module Variables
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

################################################################################
# Network Configuration
################################################################################

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "database_subnet_ids" {
  description = "Database subnet IDs"
  type        = list(string)
}

################################################################################
# Security Configuration
################################################################################

variable "kms_key_arn" {
  description = "KMS key ARN for encryption"
  type        = string
}

variable "oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA"
  type        = string
}

variable "oidc_provider" {
  description = "OIDC provider URL (without https://)"
  type        = string
}

################################################################################
# Unleash Configuration
################################################################################

variable "unleash_domain" {
  description = "Domain name for Unleash server"
  type        = string
}

variable "unleash_version" {
  description = "Unleash Docker image version"
  type        = string
  default     = "5.9.3"
}

variable "unleash_helm_version" {
  description = "Unleash Helm chart version"
  type        = string
  default     = "5.4.0"
}

################################################################################
# Unleash Proxy Configuration
################################################################################

variable "deploy_unleash_proxy" {
  description = "Deploy Unleash Proxy for client-side SDKs"
  type        = bool
  default     = true
}

variable "unleash_proxy_version" {
  description = "Unleash Proxy Docker image version"
  type        = string
  default     = "0.17.1"
}

variable "unleash_proxy_helm_version" {
  description = "Unleash Proxy Helm chart version"
  type        = string
  default     = "0.2.0"
}

################################################################################
# Monitoring
################################################################################

variable "enable_monitoring" {
  description = "Enable Prometheus monitoring"
  type        = bool
  default     = true
}

################################################################################
# External Secrets
################################################################################

variable "deploy_external_secrets" {
  description = "Deploy ExternalSecret for application integration"
  type        = bool
  default     = true
}

################################################################################
# Tags
################################################################################

variable "tags" {
  description = "Resource tags"
  type        = map(string)
  default     = {}
}
