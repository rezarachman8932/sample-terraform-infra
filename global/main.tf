# =============================================================================
# Global Resources Module
# Knowledge Catalyst - DNS, CDN, and Global Load Balancing
# =============================================================================
# This module manages global resources that span all regions:
# - Route 53 DNS with health checks and failover
# - CloudFront CDN for static assets and API caching
# - AWS Global Accelerator for multi-region traffic routing
# - ACM Certificates for TLS
# =============================================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.20"
    }
  }
}

# -----------------------------------------------------------------------------
# Route 53 Hosted Zones
# -----------------------------------------------------------------------------

# Primary domain zone
resource "aws_route53_zone" "primary" {
  name    = var.domain_name
  comment = "Primary DNS zone for ${var.project_name}"

  tags = merge(var.tags, {
    Name = var.domain_name
  })
}

# Private hosted zone for internal services
resource "aws_route53_zone" "internal" {
  name    = "internal.${var.domain_name}"
  comment = "Internal DNS zone for ${var.project_name}"

  dynamic "vpc" {
    for_each = var.vpc_ids
    content {
      vpc_id     = vpc.value.vpc_id
      vpc_region = vpc.value.region
    }
  }

  tags = merge(var.tags, {
    Name = "internal.${var.domain_name}"
    Type = "private"
  })
}

# -----------------------------------------------------------------------------
# ACM Certificates
# -----------------------------------------------------------------------------

# Global certificate (us-east-1 required for CloudFront)
resource "aws_acm_certificate" "global" {
  provider = aws.us_east_1

  domain_name       = var.domain_name
  validation_method = "DNS"

  subject_alternative_names = [
    "*.${var.domain_name}",
    "*.api.${var.domain_name}",
    "*.app.${var.domain_name}"
  ]

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(var.tags, {
    Name = "${var.project_name}-global-cert"
  })
}

# Certificate validation records
resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.global.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  allow_overwrite = true
  name            = each.value.name
  records         = [each.value.record]
  ttl             = 60
  type            = each.value.type
  zone_id         = aws_route53_zone.primary.zone_id
}

resource "aws_acm_certificate_validation" "global" {
  provider = aws.us_east_1

  certificate_arn         = aws_acm_certificate.global.arn
  validation_record_fqdns = [for record in aws_route53_record.cert_validation : record.fqdn]
}

# Regional certificates
resource "aws_acm_certificate" "regional" {
  for_each = var.regions

  domain_name       = var.domain_name
  validation_method = "DNS"

  subject_alternative_names = [
    "*.${var.domain_name}",
    "*.${each.key}.${var.domain_name}"
  ]

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(var.tags, {
    Name   = "${var.project_name}-${each.key}-cert"
    Region = each.key
  })
}

# -----------------------------------------------------------------------------
# CloudFront Distribution - Static Assets
# -----------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "static_assets" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${var.project_name} Static Assets CDN"
  default_root_object = "index.html"
  price_class         = "PriceClass_All"
  http_version        = "http2and3"

  aliases = [
    "static.${var.domain_name}",
    "assets.${var.domain_name}"
  ]

  # Origin - S3 bucket with OAC
  origin {
    domain_name              = var.static_assets_bucket_domain
    origin_id                = "S3-static-assets"
    origin_access_control_id = aws_cloudfront_origin_access_control.static_assets.id
  }

  # Default cache behavior
  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "S3-static-assets"

    forwarded_values {
      query_string = false
      headers      = ["Origin", "Access-Control-Request-Method", "Access-Control-Request-Headers"]

      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 86400    # 1 day
    max_ttl                = 31536000 # 1 year
    compress               = true

    # Security headers
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security_headers.id
  }

  # Cache behavior for versioned assets (immutable)
  ordered_cache_behavior {
    path_pattern     = "/v*/*"
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "S3-static-assets"

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 31536000 # 1 year
    default_ttl            = 31536000
    max_ttl                = 31536000
    compress               = true

    response_headers_policy_id = aws_cloudfront_response_headers_policy.security_headers.id
  }

  # Geographic restrictions (optional, for compliance)
  restrictions {
    geo_restriction {
      restriction_type = var.geo_restriction_type
      locations        = var.geo_restriction_locations
    }
  }

  # TLS certificate
  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate.global.arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  # WAF integration
  web_acl_id = var.waf_web_acl_arn

  # Logging
  logging_config {
    include_cookies = false
    bucket          = var.logs_bucket_domain
    prefix          = "cloudfront/static-assets/"
  }

  tags = merge(var.tags, {
    Name = "${var.project_name}-static-cdn"
  })
}

# Origin Access Control for S3
resource "aws_cloudfront_origin_access_control" "static_assets" {
  name                              = "${var.project_name}-static-assets-oac"
  description                       = "OAC for static assets S3 bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Security headers policy
resource "aws_cloudfront_response_headers_policy" "security_headers" {
  name    = "${var.project_name}-security-headers"
  comment = "Security headers for ${var.project_name}"

  security_headers_config {
    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "DENY"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }

    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }

    xss_protection {
      mode_block = true
      protection = true
      override   = true
    }

    content_security_policy {
      content_security_policy = "default-src 'self'; img-src 'self' data: https:; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline';"
      override                = true
    }
  }

  cors_config {
    access_control_allow_credentials = false

    access_control_allow_headers {
      items = ["Authorization", "Content-Type", "X-Requested-With"]
    }

    access_control_allow_methods {
      items = ["GET", "HEAD", "OPTIONS"]
    }

    access_control_allow_origins {
      items = var.cors_allowed_origins
    }

    access_control_max_age_sec = 86400
    origin_override            = true
  }
}

# -----------------------------------------------------------------------------
# CloudFront Distribution - API Gateway (Optional caching)
# -----------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "api" {
  count = var.enable_api_cdn ? 1 : 0

  enabled         = true
  is_ipv6_enabled = true
  comment         = "${var.project_name} API CDN"
  price_class     = "PriceClass_All"
  http_version    = "http2and3"

  aliases = ["api.${var.domain_name}"]

  # Origin - API Gateway or ALB
  origin {
    domain_name = var.api_origin_domain
    origin_id   = "API-origin"

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }

    custom_header {
      name  = "X-Origin-Verify"
      value = var.origin_verify_header
    }
  }

  # Default cache behavior - minimal caching for API
  default_cache_behavior {
    allowed_methods  = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods   = ["GET", "HEAD", "OPTIONS"]
    target_origin_id = "API-origin"

    forwarded_values {
      query_string = true
      headers      = ["Authorization", "Accept", "Accept-Language", "X-Tenant-ID", "X-Request-ID"]

      cookies {
        forward = "all"
      }
    }

    viewer_protocol_policy = "https-only"
    min_ttl                = 0
    default_ttl            = 0 # No caching by default for API
    max_ttl                = 86400
    compress               = true

    response_headers_policy_id = aws_cloudfront_response_headers_policy.api_headers.id
  }

  # Cache behavior for cacheable endpoints
  ordered_cache_behavior {
    path_pattern     = "/api/v*/public/*"
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "API-origin"

    forwarded_values {
      query_string = true
      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "https-only"
    min_ttl                = 60
    default_ttl            = 300 # 5 minutes for public endpoints
    max_ttl                = 3600
    compress               = true
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate.global.arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  web_acl_id = var.waf_web_acl_arn

  logging_config {
    include_cookies = true
    bucket          = var.logs_bucket_domain
    prefix          = "cloudfront/api/"
  }

  tags = merge(var.tags, {
    Name = "${var.project_name}-api-cdn"
  })
}

# API headers policy
resource "aws_cloudfront_response_headers_policy" "api_headers" {
  name    = "${var.project_name}-api-headers"
  comment = "API response headers for ${var.project_name}"

  security_headers_config {
    content_type_options {
      override = true
    }

    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
  }

  cors_config {
    access_control_allow_credentials = true

    access_control_allow_headers {
      items = ["*"]
    }

    access_control_allow_methods {
      items = ["GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"]
    }

    access_control_allow_origins {
      items = var.cors_allowed_origins
    }

    access_control_expose_headers {
      items = ["X-Request-ID", "X-Correlation-ID", "X-RateLimit-Limit", "X-RateLimit-Remaining"]
    }

    access_control_max_age_sec = 86400
    origin_override            = false
  }
}

# -----------------------------------------------------------------------------
# AWS Global Accelerator
# -----------------------------------------------------------------------------

resource "aws_globalaccelerator_accelerator" "main" {
  name            = "${var.project_name}-global-accelerator"
  ip_address_type = "IPV4"
  enabled         = true

  attributes {
    flow_logs_enabled   = true
    flow_logs_s3_bucket = var.logs_bucket_name
    flow_logs_s3_prefix = "global-accelerator/"
  }

  tags = merge(var.tags, {
    Name = "${var.project_name}-global-accelerator"
  })
}

resource "aws_globalaccelerator_listener" "https" {
  accelerator_arn = aws_globalaccelerator_accelerator.main.id
  client_affinity = "SOURCE_IP"
  protocol        = "TCP"

  port_range {
    from_port = 443
    to_port   = 443
  }
}

# Endpoint groups per region
resource "aws_globalaccelerator_endpoint_group" "regional" {
  for_each = var.regional_alb_arns

  listener_arn = aws_globalaccelerator_listener.https.id

  endpoint_group_region         = each.value.region
  health_check_interval_seconds = 10
  health_check_path             = "/health"
  health_check_port             = 443
  health_check_protocol         = "HTTPS"
  threshold_count               = 3
  traffic_dial_percentage       = each.value.traffic_percentage

  endpoint_configuration {
    endpoint_id                    = each.value.alb_arn
    weight                         = 100
    client_ip_preservation_enabled = true
  }

  port_override {
    endpoint_port = 443
    listener_port = 443
  }
}

# -----------------------------------------------------------------------------
# Route 53 DNS Records
# -----------------------------------------------------------------------------

# Apex domain - Global Accelerator
resource "aws_route53_record" "apex" {
  zone_id = aws_route53_zone.primary.zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = aws_globalaccelerator_accelerator.main.dns_name
    zone_id                = aws_globalaccelerator_accelerator.main.hosted_zone_id
    evaluate_target_health = true
  }
}

# WWW subdomain
resource "aws_route53_record" "www" {
  zone_id = aws_route53_zone.primary.zone_id
  name    = "www.${var.domain_name}"
  type    = "CNAME"
  ttl     = 300
  records = [var.domain_name]
}

# Static assets - CloudFront
resource "aws_route53_record" "static" {
  zone_id = aws_route53_zone.primary.zone_id
  name    = "static.${var.domain_name}"
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.static_assets.domain_name
    zone_id                = aws_cloudfront_distribution.static_assets.hosted_zone_id
    evaluate_target_health = false
  }
}

# API endpoint - CloudFront or Global Accelerator
resource "aws_route53_record" "api" {
  zone_id = aws_route53_zone.primary.zone_id
  name    = "api.${var.domain_name}"
  type    = "A"

  alias {
    name                   = var.enable_api_cdn ? aws_cloudfront_distribution.api[0].domain_name : aws_globalaccelerator_accelerator.main.dns_name
    zone_id                = var.enable_api_cdn ? aws_cloudfront_distribution.api[0].hosted_zone_id : aws_globalaccelerator_accelerator.main.hosted_zone_id
    evaluate_target_health = true
  }
}

# Regional endpoints with latency-based routing
resource "aws_route53_record" "regional_api" {
  for_each = var.regional_alb_arns

  zone_id        = aws_route53_zone.primary.zone_id
  name           = "api-${each.key}.${var.domain_name}"
  type           = "A"
  set_identifier = each.key

  alias {
    name                   = each.value.alb_dns
    zone_id                = each.value.alb_zone_id
    evaluate_target_health = true
  }

  latency_routing_policy {
    region = each.value.region
  }
}

# App subdomain - regional with latency routing
resource "aws_route53_record" "app" {
  for_each = var.regional_alb_arns

  zone_id        = aws_route53_zone.primary.zone_id
  name           = "app.${var.domain_name}"
  type           = "A"
  set_identifier = "${each.key}-app"

  alias {
    name                   = each.value.alb_dns
    zone_id                = each.value.alb_zone_id
    evaluate_target_health = true
  }

  latency_routing_policy {
    region = each.value.region
  }
}

# Health check for each region
resource "aws_route53_health_check" "regional" {
  for_each = var.regional_alb_arns

  fqdn              = "api-${each.key}.${var.domain_name}"
  port              = 443
  type              = "HTTPS"
  resource_path     = "/health"
  failure_threshold = 3
  request_interval  = 10

  regions = ["us-east-1", "eu-west-1", "ap-southeast-1"]

  tags = merge(var.tags, {
    Name   = "${var.project_name}-health-${each.key}"
    Region = each.key
  })
}

# -----------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------

variable "project_name" {
  description = "Project name"
  type        = string
}

variable "domain_name" {
  description = "Primary domain name"
  type        = string
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}

variable "vpc_ids" {
  description = "VPC IDs for private hosted zone association"
  type = list(object({
    vpc_id = string
    region = string
  }))
  default = []
}

variable "regions" {
  description = "Map of region codes to AWS region names"
  type        = map(string)
  default = {
    apac     = "ap-southeast-1"
    emea     = "eu-central-1"
    americas = "us-east-1"
  }
}

variable "static_assets_bucket_domain" {
  description = "Domain name of the S3 bucket for static assets"
  type        = string
}

variable "logs_bucket_domain" {
  description = "Domain name of the S3 bucket for access logs"
  type        = string
}

variable "logs_bucket_name" {
  description = "Name of the S3 bucket for access logs"
  type        = string
}

variable "geo_restriction_type" {
  description = "Type of geo restriction (none, whitelist, blacklist)"
  type        = string
  default     = "none"
}

variable "geo_restriction_locations" {
  description = "List of country codes for geo restriction"
  type        = list(string)
  default     = []
}

variable "waf_web_acl_arn" {
  description = "ARN of the WAF Web ACL"
  type        = string
  default     = null
}

variable "cors_allowed_origins" {
  description = "List of allowed origins for CORS"
  type        = list(string)
  default     = ["*"]
}

variable "enable_api_cdn" {
  description = "Enable CloudFront CDN for API endpoints"
  type        = bool
  default     = false
}

variable "api_origin_domain" {
  description = "Domain name of the API origin (ALB or API Gateway)"
  type        = string
  default     = ""
}

variable "origin_verify_header" {
  description = "Secret header value to verify CloudFront origin"
  type        = string
  default     = ""
  sensitive   = true
}

variable "regional_alb_arns" {
  description = "Map of regional ALB configurations"
  type = map(object({
    alb_arn            = string
    alb_dns            = string
    alb_zone_id        = string
    region             = string
    traffic_percentage = number
  }))
  default = {}
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

output "route53_zone_id" {
  description = "Route 53 hosted zone ID"
  value       = aws_route53_zone.primary.zone_id
}

output "route53_zone_name_servers" {
  description = "Route 53 name servers"
  value       = aws_route53_zone.primary.name_servers
}

output "internal_zone_id" {
  description = "Internal Route 53 hosted zone ID"
  value       = aws_route53_zone.internal.zone_id
}

output "global_certificate_arn" {
  description = "ARN of the global ACM certificate"
  value       = aws_acm_certificate.global.arn
}

output "regional_certificate_arns" {
  description = "Map of regional ACM certificate ARNs"
  value       = { for k, v in aws_acm_certificate.regional : k => v.arn }
}

output "cloudfront_static_distribution_id" {
  description = "CloudFront distribution ID for static assets"
  value       = aws_cloudfront_distribution.static_assets.id
}

output "cloudfront_static_domain_name" {
  description = "CloudFront domain name for static assets"
  value       = aws_cloudfront_distribution.static_assets.domain_name
}

output "cloudfront_api_distribution_id" {
  description = "CloudFront distribution ID for API (if enabled)"
  value       = var.enable_api_cdn ? aws_cloudfront_distribution.api[0].id : null
}

output "global_accelerator_dns_name" {
  description = "DNS name of the Global Accelerator"
  value       = aws_globalaccelerator_accelerator.main.dns_name
}

output "global_accelerator_ip_addresses" {
  description = "IP addresses of the Global Accelerator"
  value       = aws_globalaccelerator_accelerator.main.ip_sets[0].ip_addresses
}

output "health_check_ids" {
  description = "Map of Route 53 health check IDs"
  value       = { for k, v in aws_route53_health_check.regional : k => v.id }
}
