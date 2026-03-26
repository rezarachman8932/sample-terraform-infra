################################################################################
# Knowledge Catalyst - Frontend Module Variables
################################################################################

variable "project_name" {
  description = "Project name"
  type        = string
  default     = "kc"
}

variable "environment" {
  description = "Environment (dev, staging, production)"
  type        = string
  
  validation {
    condition     = contains(["dev", "staging", "production"], var.environment)
    error_message = "Environment must be dev, staging, or production."
  }
}

variable "region_code" {
  description = "Region code (apac, emea, americas)"
  type        = string
  
  validation {
    condition     = contains(["apac", "emea", "americas"], var.region_code)
    error_message = "Region code must be apac, emea, or americas."
  }
}

variable "aws_region" {
  description = "AWS region"
  type        = string
}

################################################################################
# Deployment Type
################################################################################

variable "deployment_type" {
  description = "Frontend deployment type: ecs, vercel, or amplify"
  type        = string
  default     = "ecs"
  
  validation {
    condition     = contains(["ecs", "vercel", "amplify"], var.deployment_type)
    error_message = "Deployment type must be ecs, vercel, or amplify."
  }
}

################################################################################
# Network Configuration
################################################################################

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs for ALB"
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for ECS tasks"
  type        = list(string)
}

################################################################################
# Security Configuration
################################################################################

variable "kms_key_arn" {
  description = "KMS key ARN for encryption"
  type        = string
}

variable "secrets_arn" {
  description = "Secrets Manager secret ARN"
  type        = string
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN for ALB HTTPS"
  type        = string
}

variable "cloudfront_certificate_arn" {
  description = "ACM certificate ARN for CloudFront (must be in us-east-1)"
  type        = string
  default     = null
}

variable "waf_web_acl_arn" {
  description = "WAF Web ACL ARN"
  type        = string
  default     = null
}

variable "cloudfront_secret" {
  description = "Secret header value for CloudFront to ALB authentication"
  type        = string
  default     = ""
  sensitive   = true
}

################################################################################
# Container Configuration
################################################################################

variable "ecr_repository_url" {
  description = "ECR repository URL"
  type        = string
  default     = ""
}

variable "image_tag" {
  description = "Docker image tag"
  type        = string
  default     = "latest"
}

################################################################################
# Storage Configuration
################################################################################

variable "data_bucket_arn" {
  description = "Data bucket ARN for task role access"
  type        = string
  default     = ""
}

variable "logs_bucket_id" {
  description = "Logs bucket ID for access logs"
  type        = string
  default     = ""
}

variable "static_assets_bucket_domain" {
  description = "S3 bucket domain for static assets"
  type        = string
  default     = ""
}

################################################################################
# Domain Configuration
################################################################################

variable "domain_name" {
  description = "Primary domain name"
  type        = string
}

variable "api_gateway_url" {
  description = "API Gateway URL for frontend apps"
  type        = string
  default     = ""
}

################################################################################
# Autoscaling Configuration
################################################################################

variable "autoscaling_enabled" {
  description = "Enable ECS service autoscaling"
  type        = bool
  default     = true
}

variable "autoscaling_config" {
  description = "Autoscaling configuration"
  type = object({
    min_capacity        = number
    max_capacity        = number
    cpu_threshold       = number
    memory_threshold    = number
    requests_per_target = number
  })
  default = {
    min_capacity        = 2
    max_capacity        = 20
    cpu_threshold       = 70
    memory_threshold    = 80
    requests_per_target = 1000
  }
}

################################################################################
# CDN Configuration
################################################################################

variable "cdn_enabled" {
  description = "Enable CloudFront CDN"
  type        = bool
  default     = true
}

variable "geo_restriction_type" {
  description = "CloudFront geo restriction type (none, whitelist, blacklist)"
  type        = string
  default     = "none"
}

variable "geo_restriction_locations" {
  description = "CloudFront geo restriction country codes"
  type        = list(string)
  default     = []
}

################################################################################
# Vercel Configuration
################################################################################

variable "vercel_config" {
  description = "Vercel configuration"
  type = object({
    github_repo = string
    region      = string
  })
  default = {
    github_repo = ""
    region      = "sin1"
  }
}

################################################################################
# Amplify Configuration
################################################################################

variable "amplify_config" {
  description = "AWS Amplify configuration"
  type = object({
    repository_url = string
    github_token   = string
  })
  default = {
    repository_url = ""
    github_token   = ""
  }
  sensitive = true
}

################################################################################
# Logging Configuration
################################################################################

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 90
}

################################################################################
# Tags
################################################################################

variable "tags" {
  description = "Resource tags"
  type        = map(string)
  default     = {}
}
