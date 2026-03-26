# =============================================================================
# Security Module - Enterprise Security Controls
# =============================================================================
# WAF rules for OWASP Top 10 protection
# AWS Shield Advanced for DDoS protection
# IAM roles and policies with least privilege
# Security groups with strict isolation
# =============================================================================

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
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

variable "enable_waf" {
  type    = bool
  default = true
}

variable "enable_shield_advanced" {
  type    = bool
  default = true
}

variable "waf_rate_limit" {
  type    = number
  default = 2000
}

variable "waf_blocked_countries" {
  type    = list(string)
  default = []
}

variable "allowed_ip_ranges" {
  type    = list(string)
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
    Module      = "security"
    Environment = var.environment
    Region      = var.region_code
  })
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# =============================================================================
# WAF v2 Web ACL
# =============================================================================

# -----------------------------------------------------------------------------
# IP Set for Allowed IPs
# -----------------------------------------------------------------------------
resource "aws_wafv2_ip_set" "allowed_ips" {
  count = var.enable_waf && length(var.allowed_ip_ranges) > 0 ? 1 : 0
  
  name               = "${local.name_prefix}-allowed-ips"
  description        = "Allowed IP addresses"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"
  addresses          = var.allowed_ip_ranges
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# WAF Web ACL
# -----------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "main" {
  count = var.enable_waf ? 1 : 0
  
  name        = "${local.name_prefix}-waf"
  description = "WAF Web ACL for ${local.name_prefix}"
  scope       = "REGIONAL"
  
  default_action {
    allow {}
  }
  
  # Rule 1: AWS Managed Rules - Core Rule Set (OWASP)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 1
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
        
        rule_action_override {
          action_to_use {
            count {}
          }
          name = "SizeRestrictions_BODY"
        }
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "AWSManagedRulesCommonRuleSetMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 2: AWS Managed Rules - Known Bad Inputs
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 2
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "AWSManagedRulesKnownBadInputsRuleSetMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 3: AWS Managed Rules - SQL Injection
  rule {
    name     = "AWSManagedRulesSQLiRuleSet"
    priority = 3
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesSQLiRuleSet"
        vendor_name = "AWS"
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "AWSManagedRulesSQLiRuleSetMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 4: AWS Managed Rules - Linux OS
  rule {
    name     = "AWSManagedRulesLinuxRuleSet"
    priority = 4
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesLinuxRuleSet"
        vendor_name = "AWS"
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "AWSManagedRulesLinuxRuleSetMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 5: Rate Limiting
  rule {
    name     = "RateLimitRule"
    priority = 5
    
    action {
      block {}
    }
    
    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit
        aggregate_key_type = "IP"
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "RateLimitRuleMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 6: Geographic Blocking (if specified)
  dynamic "rule" {
    for_each = length(var.waf_blocked_countries) > 0 ? [1] : []
    content {
      name     = "GeoBlockRule"
      priority = 6
      
      action {
        block {}
      }
      
      statement {
        geo_match_statement {
          country_codes = var.waf_blocked_countries
        }
      }
      
      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name               = "GeoBlockRuleMetric"
        sampled_requests_enabled  = true
      }
    }
  }
  
  # Rule 7: Block Bad Bots
  rule {
    name     = "AWSManagedRulesBotControlRuleSet"
    priority = 7
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesBotControlRuleSet"
        vendor_name = "AWS"
        
        managed_rule_group_configs {
          aws_managed_rules_bot_control_rule_set {
            inspection_level = "COMMON"
          }
        }
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "AWSManagedRulesBotControlRuleSetMetric"
      sampled_requests_enabled  = true
    }
  }
  
  # Rule 8: API Protection
  rule {
    name     = "APIProtectionRule"
    priority = 8
    
    action {
      block {}
    }
    
    statement {
      or_statement {
        statement {
          byte_match_statement {
            field_to_match {
              uri_path {}
            }
            positional_constraint = "CONTAINS"
            search_string         = "../"
            text_transformation {
              priority = 0
              type     = "URL_DECODE"
            }
          }
        }
        statement {
          byte_match_statement {
            field_to_match {
              uri_path {}
            }
            positional_constraint = "CONTAINS"
            search_string         = "/etc/"
            text_transformation {
              priority = 0
              type     = "URL_DECODE"
            }
          }
        }
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name               = "APIProtectionRuleMetric"
      sampled_requests_enabled  = true
    }
  }
  
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name               = "${local.name_prefix}-waf-metric"
    sampled_requests_enabled  = true
  }
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# WAF Logging
# -----------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "waf" {
  count = var.enable_waf ? 1 : 0
  
  name              = "aws-waf-logs-${local.name_prefix}"
  retention_in_days = 90
  
  tags = local.common_tags
}

resource "aws_wafv2_web_acl_logging_configuration" "main" {
  count = var.enable_waf ? 1 : 0
  
  log_destination_configs = [aws_cloudwatch_log_group.waf[0].arn]
  resource_arn           = aws_wafv2_web_acl.main[0].arn
  
  logging_filter {
    default_behavior = "DROP"
    
    filter {
      behavior = "KEEP"
      
      condition {
        action_condition {
          action = "BLOCK"
        }
      }
      
      requirement = "MEETS_ANY"
    }
    
    filter {
      behavior = "KEEP"
      
      condition {
        action_condition {
          action = "COUNT"
        }
      }
      
      requirement = "MEETS_ANY"
    }
  }
}

# =============================================================================
# AWS Shield Advanced
# =============================================================================
resource "aws_shield_protection" "alb" {
  count = var.enable_shield_advanced ? 1 : 0
  
  name         = "${local.name_prefix}-alb-shield"
  resource_arn = "arn:aws:elasticloadbalancing:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:loadbalancer/app/${local.name_prefix}-alb/*"
  
  tags = local.common_tags
}

# =============================================================================
# IAM Roles and Policies
# =============================================================================

# -----------------------------------------------------------------------------
# Application IAM Role (for EKS pods via IRSA)
# -----------------------------------------------------------------------------
resource "aws_iam_role" "application" {
  name = "${local.name_prefix}-application-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/oidc.eks.${data.aws_region.current.name}.amazonaws.com/id/*"
      }
      Condition = {
        StringLike = {
          "oidc.eks.${data.aws_region.current.name}.amazonaws.com/id/*:sub" = "system:serviceaccount:*:*"
        }
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "application_s3" {
  name = "${local.name_prefix}-application-s3-policy"
  role = aws_iam_role.application.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::${local.name_prefix}-data-*",
          "arn:aws:s3:::${local.name_prefix}-data-*/*"
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy" "application_secrets" {
  name = "${local.name_prefix}-application-secrets-policy"
  role = aws_iam_role.application.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${var.project_name}/${var.environment}/*"
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "secretsmanager.${data.aws_region.current.name}.amazonaws.com"
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "application_kafka" {
  name = "${local.name_prefix}-application-kafka-policy"
  role = aws_iam_role.application.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "kafka-cluster:Connect",
          "kafka-cluster:DescribeCluster",
          "kafka-cluster:AlterCluster"
        ]
        Resource = "arn:aws:kafka:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:cluster/${local.name_prefix}-*/*"
      },
      {
        Effect = "Allow"
        Action = [
          "kafka-cluster:*Topic*",
          "kafka-cluster:ReadData",
          "kafka-cluster:WriteData"
        ]
        Resource = "arn:aws:kafka:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:topic/${local.name_prefix}-*/*"
      },
      {
        Effect = "Allow"
        Action = [
          "kafka-cluster:AlterGroup",
          "kafka-cluster:DescribeGroup"
        ]
        Resource = "arn:aws:kafka:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:group/${local.name_prefix}-*/*"
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# CI/CD IAM Role
# -----------------------------------------------------------------------------
resource "aws_iam_role" "cicd" {
  name = "${local.name_prefix}-cicd-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "codebuild.amazonaws.com"
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "cicd_ecr" {
  name = "${local.name_prefix}-cicd-ecr-policy"
  role = aws_iam_role.cicd.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage",
          "ecr:PutImage",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload"
        ]
        Resource = "arn:aws:ecr:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:repository/${var.project_name}/*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "cicd_eks" {
  name = "${local.name_prefix}-cicd-eks-policy"
  role = aws_iam_role.cicd.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "eks:DescribeCluster",
          "eks:ListClusters"
        ]
        Resource = "*"
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# Monitoring IAM Role
# -----------------------------------------------------------------------------
resource "aws_iam_role" "monitoring" {
  name = "${local.name_prefix}-monitoring-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/oidc.eks.${data.aws_region.current.name}.amazonaws.com/id/*"
      }
      Condition = {
        StringLike = {
          "oidc.eks.${data.aws_region.current.name}.amazonaws.com/id/*:sub" = "system:serviceaccount:monitoring:*"
        }
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "monitoring_cloudwatch" {
  name = "${local.name_prefix}-monitoring-cloudwatch-policy"
  role = aws_iam_role.monitoring.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "cloudwatch:PutMetricData",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:ListMetrics",
          "cloudwatch:GetMetricData"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Resource = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/*"
      }
    ]
  })
}

# =============================================================================
# Security Groups
# =============================================================================

# -----------------------------------------------------------------------------
# Application Load Balancer Security Group
# -----------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Security group for Application Load Balancer"
  vpc_id      = var.vpc_id
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb-sg"
  })
}

resource "aws_security_group_rule" "alb_ingress_https" {
  type              = "ingress"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from internet"
}

resource "aws_security_group_rule" "alb_ingress_http" {
  type              = "ingress"
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from internet (redirect to HTTPS)"
}

resource "aws_security_group_rule" "alb_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
}

# -----------------------------------------------------------------------------
# Application Security Group
# -----------------------------------------------------------------------------
resource "aws_security_group" "application" {
  name        = "${local.name_prefix}-application-sg"
  description = "Security group for application workloads"
  vpc_id      = var.vpc_id
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-application-sg"
  })
}

resource "aws_security_group_rule" "application_ingress_alb" {
  type                     = "ingress"
  from_port                = 8080
  to_port                  = 8080
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.alb.id
  security_group_id        = aws_security_group.application.id
  description              = "Application traffic from ALB"
}

resource "aws_security_group_rule" "application_ingress_self" {
  type              = "ingress"
  from_port         = 0
  to_port           = 65535
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.application.id
  description       = "Internal communication"
}

resource "aws_security_group_rule" "application_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.application.id
}

# =============================================================================
# Outputs
# =============================================================================
output "waf_web_acl_arn" {
  description = "WAF Web ACL ARN"
  value       = var.enable_waf ? aws_wafv2_web_acl.main[0].arn : null
}

output "waf_web_acl_id" {
  description = "WAF Web ACL ID"
  value       = var.enable_waf ? aws_wafv2_web_acl.main[0].id : null
}

output "alb_security_group_id" {
  description = "ALB security group ID"
  value       = aws_security_group.alb.id
}

output "application_security_group_id" {
  description = "Application security group ID"
  value       = aws_security_group.application.id
}

output "application_role_arn" {
  description = "Application IAM role ARN"
  value       = aws_iam_role.application.arn
}

output "cicd_role_arn" {
  description = "CI/CD IAM role ARN"
  value       = aws_iam_role.cicd.arn
}

output "monitoring_role_arn" {
  description = "Monitoring IAM role ARN"
  value       = aws_iam_role.monitoring.arn
}
