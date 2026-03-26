################################################################################
# Knowledge Catalyst - Frontend Module
# Multi-Tenant Frontend Deployment: ECS Fargate, Vercel, AWS Amplify
# Uber-Scale Architecture - Supporting 1,300+ Institutional Clients
################################################################################

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
    }
    vercel = {
      source  = "vercel/vercel"
      version = "~> 1.4"
    }
  }
}

################################################################################
# Local Variables
################################################################################

locals {
  name_prefix = "${var.project_name}-${var.environment}-${var.region_code}"
  
  common_tags = merge(var.tags, {
    Module      = "frontend"
    Component   = "presentation-tier"
    Terraform   = "true"
  })
  
  # Frontend application configurations
  frontend_apps = {
    portal = {
      name        = "portal"
      description = "Main credential portal application"
      path        = "/portal/*"
      priority    = 100
      health_path = "/health"
      cpu         = 512
      memory      = 1024
    }
    admin = {
      name        = "admin"
      description = "Administrative dashboard"
      path        = "/admin/*"
      priority    = 200
      health_path = "/health"
      cpu         = 256
      memory      = 512
    }
    verify = {
      name        = "verify"
      description = "Public verification portal"
      path        = "/verify/*"
      priority    = 300
      health_path = "/health"
      cpu         = 256
      memory      = 512
    }
    widget = {
      name        = "widget"
      description = "Embeddable verification widget"
      path        = "/widget/*"
      priority    = 400
      health_path = "/health"
      cpu         = 256
      memory      = 512
    }
  }
}

################################################################################
# Option 1: AWS ECS Fargate (Full Control)
################################################################################

# ECS Cluster
resource "aws_ecs_cluster" "frontend" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name = "${local.name_prefix}-frontend"
  
  setting {
    name  = "containerInsights"
    value = var.environment == "production" ? "enabled" : "disabled"
  }
  
  configuration {
    execute_command_configuration {
      kms_key_id = var.kms_key_arn
      logging    = "OVERRIDE"
      
      log_configuration {
        cloud_watch_encryption_enabled = true
        cloud_watch_log_group_name     = aws_cloudwatch_log_group.ecs_exec[0].name
      }
    }
  }
  
  tags = local.common_tags
}

# ECS Cluster Capacity Providers
resource "aws_ecs_cluster_capacity_providers" "frontend" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  cluster_name = aws_ecs_cluster.frontend[0].name
  
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]
  
  default_capacity_provider_strategy {
    capacity_provider = var.environment == "production" ? "FARGATE" : "FARGATE_SPOT"
    weight            = 100
    base              = var.environment == "production" ? 2 : 1
  }
}

# CloudWatch Log Group for ECS Exec
resource "aws_cloudwatch_log_group" "ecs_exec" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name              = "/aws/ecs/${local.name_prefix}-frontend/exec"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
  
  tags = local.common_tags
}

# ECS Task Definition for each frontend app
resource "aws_ecs_task_definition" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  family                   = "${local.name_prefix}-${each.value.name}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.ecs_execution[0].arn
  task_role_arn            = aws_iam_role.ecs_task[0].arn
  
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }
  
  container_definitions = jsonencode([
    {
      name      = each.value.name
      image     = "${var.ecr_repository_url}/${each.value.name}:${var.image_tag}"
      essential = true
      
      portMappings = [
        {
          containerPort = 3000
          hostPort      = 3000
          protocol      = "tcp"
        }
      ]
      
      environment = [
        {
          name  = "NODE_ENV"
          value = var.environment
        },
        {
          name  = "APP_NAME"
          value = each.value.name
        },
        {
          name  = "REGION"
          value = var.region_code
        },
        {
          name  = "LOG_LEVEL"
          value = var.environment == "production" ? "info" : "debug"
        }
      ]
      
      secrets = [
        {
          name      = "API_KEY"
          valueFrom = "${var.secrets_arn}/api-key"
        },
        {
          name      = "DATABASE_URL"
          valueFrom = "${var.secrets_arn}/database-url"
        }
      ]
      
      healthCheck = {
        command     = ["CMD-SHELL", "curl -f http://localhost:3000${each.value.health_path} || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 60
      }
      
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.frontend[each.key].name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "ecs"
        }
      }
      
      linuxParameters = {
        initProcessEnabled = true
      }
    }
  ])
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
}

# CloudWatch Log Groups for each frontend app
resource "aws_cloudwatch_log_group" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  name              = "/aws/ecs/${local.name_prefix}/${each.value.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
}

# ECS Service for each frontend app
resource "aws_ecs_service" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  name                               = "${local.name_prefix}-${each.value.name}"
  cluster                            = aws_ecs_cluster.frontend[0].id
  task_definition                    = aws_ecs_task_definition.frontend[each.key].arn
  desired_count                      = var.environment == "production" ? 3 : 1
  launch_type                        = var.environment == "production" ? "FARGATE" : null
  platform_version                   = "LATEST"
  health_check_grace_period_seconds  = 120
  enable_execute_command             = true
  propagate_tags                     = "SERVICE"
  
  # Only use capacity provider strategy for non-production
  dynamic "capacity_provider_strategy" {
    for_each = var.environment != "production" ? [1] : []
    content {
      capacity_provider = "FARGATE_SPOT"
      weight            = 100
    }
  }
  
  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.ecs_tasks[0].id]
    assign_public_ip = false
  }
  
  load_balancer {
    target_group_arn = aws_lb_target_group.frontend[each.key].arn
    container_name   = each.value.name
    container_port   = 3000
  }
  
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  
  deployment_controller {
    type = "ECS"
  }
  
  service_registries {
    registry_arn = aws_service_discovery_service.frontend[each.key].arn
  }
  
  lifecycle {
    ignore_changes = [desired_count]
  }
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
  
  depends_on = [aws_lb_listener.https]
}

# Service Discovery Namespace
resource "aws_service_discovery_private_dns_namespace" "frontend" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name        = "${local.name_prefix}.internal"
  description = "Service discovery for frontend services"
  vpc         = var.vpc_id
  
  tags = local.common_tags
}

# Service Discovery Service for each app
resource "aws_service_discovery_service" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  name = each.value.name
  
  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.frontend[0].id
    
    dns_records {
      ttl  = 10
      type = "A"
    }
    
    routing_policy = "MULTIVALUE"
  }
  
  health_check_custom_config {
    failure_threshold = 1
  }
  
  tags = local.common_tags
}

# Application Load Balancer
resource "aws_lb" "frontend" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name               = "${local.name_prefix}-frontend"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb[0].id]
  subnets            = var.public_subnet_ids
  
  enable_deletion_protection = var.environment == "production"
  enable_http2               = true
  idle_timeout               = 60
  
  access_logs {
    bucket  = var.logs_bucket_id
    prefix  = "alb/${local.name_prefix}"
    enabled = true
  }
  
  tags = local.common_tags
}

# ALB Target Groups
resource "aws_lb_target_group" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  name        = "${local.name_prefix}-${each.value.name}"
  port        = 3000
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"
  
  health_check {
    enabled             = true
    healthy_threshold   = 2
    interval            = 30
    matcher             = "200"
    path                = each.value.health_path
    port                = "traffic-port"
    protocol            = "HTTP"
    timeout             = 5
    unhealthy_threshold = 3
  }
  
  stickiness {
    type            = "lb_cookie"
    cookie_duration = 86400
    enabled         = true
  }
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
}

# HTTPS Listener
resource "aws_lb_listener" "https" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  load_balancer_arn = aws_lb.frontend[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn
  
  default_action {
    type = "fixed-response"
    
    fixed_response {
      content_type = "application/json"
      message_body = jsonencode({ error = "Not Found" })
      status_code  = "404"
    }
  }
  
  tags = local.common_tags
}

# HTTP to HTTPS Redirect
resource "aws_lb_listener" "http_redirect" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  load_balancer_arn = aws_lb.frontend[0].arn
  port              = 80
  protocol          = "HTTP"
  
  default_action {
    type = "redirect"
    
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
  
  tags = local.common_tags
}

# Listener Rules for path-based routing
resource "aws_lb_listener_rule" "frontend" {
  for_each = var.deployment_type == "ecs" ? local.frontend_apps : {}
  
  listener_arn = aws_lb_listener.https[0].arn
  priority     = each.value.priority
  
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend[each.key].arn
  }
  
  condition {
    path_pattern {
      values = [each.value.path]
    }
  }
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
}

# Root path rule to portal
resource "aws_lb_listener_rule" "root" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  listener_arn = aws_lb_listener.https[0].arn
  priority     = 1
  
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend["portal"].arn
  }
  
  condition {
    path_pattern {
      values = ["/", "/index.html"]
    }
  }
  
  tags = local.common_tags
}

################################################################################
# ECS Auto Scaling
################################################################################

resource "aws_appautoscaling_target" "frontend" {
  for_each = var.deployment_type == "ecs" && var.autoscaling_enabled ? local.frontend_apps : {}
  
  max_capacity       = var.autoscaling_config.max_capacity
  min_capacity       = var.autoscaling_config.min_capacity
  resource_id        = "service/${aws_ecs_cluster.frontend[0].name}/${aws_ecs_service.frontend[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

# CPU-based scaling
resource "aws_appautoscaling_policy" "cpu" {
  for_each = var.deployment_type == "ecs" && var.autoscaling_enabled ? local.frontend_apps : {}
  
  name               = "${local.name_prefix}-${each.value.name}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.frontend[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.frontend[each.key].scalable_dimension
  service_namespace  = aws_appautoscaling_target.frontend[each.key].service_namespace
  
  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling_config.cpu_threshold
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
    
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

# Memory-based scaling
resource "aws_appautoscaling_policy" "memory" {
  for_each = var.deployment_type == "ecs" && var.autoscaling_enabled ? local.frontend_apps : {}
  
  name               = "${local.name_prefix}-${each.value.name}-memory"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.frontend[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.frontend[each.key].scalable_dimension
  service_namespace  = aws_appautoscaling_target.frontend[each.key].service_namespace
  
  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling_config.memory_threshold
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
    
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
  }
}

# Request count-based scaling
resource "aws_appautoscaling_policy" "requests" {
  for_each = var.deployment_type == "ecs" && var.autoscaling_enabled ? local.frontend_apps : {}
  
  name               = "${local.name_prefix}-${each.value.name}-requests"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.frontend[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.frontend[each.key].scalable_dimension
  service_namespace  = aws_appautoscaling_target.frontend[each.key].service_namespace
  
  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling_config.requests_per_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
    
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.frontend[0].arn_suffix}/${aws_lb_target_group.frontend[each.key].arn_suffix}"
    }
  }
}

################################################################################
# Security Groups
################################################################################

# ALB Security Group
resource "aws_security_group" "alb" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name        = "${local.name_prefix}-frontend-alb"
  description = "Security group for frontend ALB"
  vpc_id      = var.vpc_id
  
  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  ingress {
    description = "HTTP for redirect"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-frontend-alb"
  })
}

# ECS Tasks Security Group
resource "aws_security_group" "ecs_tasks" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name        = "${local.name_prefix}-frontend-tasks"
  description = "Security group for frontend ECS tasks"
  vpc_id      = var.vpc_id
  
  ingress {
    description     = "Container port from ALB"
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb[0].id]
  }
  
  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-frontend-tasks"
  })
}

################################################################################
# IAM Roles for ECS
################################################################################

# ECS Execution Role (for pulling images, logs, secrets)
resource "aws_iam_role" "ecs_execution" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name = "${local.name_prefix}-ecs-execution"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  role       = aws_iam_role.ecs_execution[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "ecs_execution_secrets" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name = "secrets-access"
  role = aws_iam_role.ecs_execution[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = [
          var.secrets_arn,
          "${var.secrets_arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = [
          var.kms_key_arn
        ]
      }
    ]
  })
}

# ECS Task Role (for application-level AWS access)
resource "aws_iam_role" "ecs_task" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name = "${local.name_prefix}-ecs-task"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
        Condition = {
          ArnLike = {
            "aws:SourceArn" = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
          }
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "ecs_task" {
  count = var.deployment_type == "ecs" ? 1 : 0
  
  name = "task-permissions"
  role = aws_iam_role.ecs_task[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject"
        ]
        Resource = [
          "${var.data_bucket_arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "xray:PutTraceSegments",
          "xray:PutTelemetryRecords"
        ]
        Resource = "*"
      }
    ]
  })
}

################################################################################
# Option 2: Vercel (Edge Deployment)
################################################################################

resource "vercel_project" "frontend" {
  for_each = var.deployment_type == "vercel" ? local.frontend_apps : {}
  
  name      = "${var.project_name}-${each.value.name}-${var.environment}"
  framework = "nextjs"
  
  git_repository = {
    type              = "github"
    repo              = var.vercel_config.github_repo
    production_branch = var.environment == "production" ? "main" : var.environment
  }
  
  root_directory       = "apps/${each.value.name}"
  serverless_function_region = var.vercel_config.region
  
  build_command       = "npm run build"
  output_directory    = ".next"
  install_command     = "npm ci"
  
  environment = [
    {
      key    = "NEXT_PUBLIC_API_URL"
      value  = var.api_gateway_url
      target = ["production", "preview", "development"]
    },
    {
      key    = "NEXT_PUBLIC_ENVIRONMENT"
      value  = var.environment
      target = ["production", "preview", "development"]
    },
    {
      key    = "NEXT_PUBLIC_REGION"
      value  = var.region_code
      target = ["production", "preview", "development"]
    }
  ]
}

# Vercel Domain Configuration
resource "vercel_project_domain" "frontend" {
  for_each = var.deployment_type == "vercel" ? local.frontend_apps : {}
  
  project_id = vercel_project.frontend[each.key].id
  domain     = "${each.value.name}.${var.domain_name}"
}

################################################################################
# Option 3: AWS Amplify (Full AWS Integration)
################################################################################

resource "aws_amplify_app" "frontend" {
  for_each = var.deployment_type == "amplify" ? local.frontend_apps : {}
  
  name       = "${var.project_name}-${each.value.name}-${var.environment}"
  repository = var.amplify_config.repository_url
  
  access_token = var.amplify_config.github_token
  
  build_spec = <<-EOT
    version: 1
    applications:
      - appRoot: apps/${each.value.name}
        frontend:
          phases:
            preBuild:
              commands:
                - npm ci
            build:
              commands:
                - npm run build
          artifacts:
            baseDirectory: .next
            files:
              - '**/*'
          cache:
            paths:
              - node_modules/**/*
              - .next/cache/**/*
  EOT
  
  custom_rule {
    source = "/<*>"
    status = "404-200"
    target = "/index.html"
  }
  
  custom_rule {
    source = "</^[^.]+$|\\.(?!(css|gif|ico|jpg|js|png|txt|svg|woff|woff2|ttf|map|json)$)([^.]+$)/>"
    status = "200"
    target = "/index.html"
  }
  
  environment_variables = {
    NEXT_PUBLIC_API_URL     = var.api_gateway_url
    NEXT_PUBLIC_ENVIRONMENT = var.environment
    NEXT_PUBLIC_REGION      = var.region_code
    _LIVE_UPDATES = jsonencode([
      {
        name = "Node.js version"
        pkg  = "node"
        type = "nvm"
        version = "18"
      }
    ])
  }
  
  enable_auto_branch_creation = true
  enable_branch_auto_build    = true
  enable_branch_auto_deletion = true
  
  auto_branch_creation_config {
    enable_auto_build           = true
    enable_pull_request_preview = true
    framework                   = "Next.js - SSR"
    stage                       = "DEVELOPMENT"
  }
  
  auto_branch_creation_patterns = [
    "feature/*",
    "fix/*"
  ]
  
  tags = merge(local.common_tags, {
    Application = each.value.name
  })
}

# Amplify Branch (main/production)
resource "aws_amplify_branch" "main" {
  for_each = var.deployment_type == "amplify" ? local.frontend_apps : {}
  
  app_id      = aws_amplify_app.frontend[each.key].id
  branch_name = var.environment == "production" ? "main" : var.environment
  
  framework = "Next.js - SSR"
  stage     = var.environment == "production" ? "PRODUCTION" : "DEVELOPMENT"
  
  enable_auto_build             = true
  enable_pull_request_preview   = var.environment != "production"
  enable_performance_mode       = var.environment == "production"
  
  environment_variables = {
    NODE_ENV = var.environment
  }
  
  tags = local.common_tags
}

# Amplify Domain Association
resource "aws_amplify_domain_association" "frontend" {
  for_each = var.deployment_type == "amplify" ? local.frontend_apps : {}
  
  app_id      = aws_amplify_app.frontend[each.key].id
  domain_name = var.domain_name
  
  sub_domain {
    branch_name = aws_amplify_branch.main[each.key].branch_name
    prefix      = each.value.name
  }
  
  wait_for_verification = false
}

# Amplify Webhook for CI/CD
resource "aws_amplify_webhook" "frontend" {
  for_each = var.deployment_type == "amplify" ? local.frontend_apps : {}
  
  app_id      = aws_amplify_app.frontend[each.key].id
  branch_name = aws_amplify_branch.main[each.key].branch_name
  description = "Webhook for ${each.value.name}"
}

################################################################################
# CloudFront Distribution (CDN Layer)
################################################################################

resource "aws_cloudfront_distribution" "frontend" {
  count = var.deployment_type == "ecs" && var.cdn_enabled ? 1 : 0
  
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${local.name_prefix} Frontend CDN"
  default_root_object = "index.html"
  price_class         = var.environment == "production" ? "PriceClass_All" : "PriceClass_100"
  
  aliases = [var.domain_name, "www.${var.domain_name}"]
  
  origin {
    domain_name = aws_lb.frontend[0].dns_name
    origin_id   = "alb"
    
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
    
    custom_header {
      name  = "X-Custom-Header"
      value = var.cloudfront_secret
    }
  }
  
  # Static assets from S3
  origin {
    domain_name              = var.static_assets_bucket_domain
    origin_id                = "s3-static"
    origin_access_control_id = aws_cloudfront_origin_access_control.s3[0].id
  }
  
  default_cache_behavior {
    allowed_methods  = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "alb"
    
    forwarded_values {
      query_string = true
      headers      = ["Authorization", "Host", "Origin", "Accept-Language"]
      
      cookies {
        forward = "all"
      }
    }
    
    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 0
    max_ttl                = 0
    compress               = true
    
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.security_headers[0].arn
    }
  }
  
  # Static assets cache behavior
  ordered_cache_behavior {
    path_pattern     = "/static/*"
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "s3-static"
    
    forwarded_values {
      query_string = false
      
      cookies {
        forward = "none"
      }
    }
    
    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 86400
    default_ttl            = 604800
    max_ttl                = 31536000
    compress               = true
  }
  
  # _next static files cache behavior
  ordered_cache_behavior {
    path_pattern     = "/_next/static/*"
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "alb"
    
    forwarded_values {
      query_string = false
      
      cookies {
        forward = "none"
      }
    }
    
    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 86400
    default_ttl            = 604800
    max_ttl                = 31536000
    compress               = true
  }
  
  restrictions {
    geo_restriction {
      restriction_type = var.geo_restriction_type
      locations        = var.geo_restriction_locations
    }
  }
  
  viewer_certificate {
    acm_certificate_arn      = var.cloudfront_certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
  
  logging_config {
    include_cookies = false
    bucket          = "${var.logs_bucket_id}.s3.amazonaws.com"
    prefix          = "cloudfront/${local.name_prefix}/"
  }
  
  web_acl_id = var.waf_web_acl_arn
  
  tags = local.common_tags
}

# CloudFront Origin Access Control for S3
resource "aws_cloudfront_origin_access_control" "s3" {
  count = var.deployment_type == "ecs" && var.cdn_enabled ? 1 : 0
  
  name                              = "${local.name_prefix}-s3-oac"
  description                       = "OAC for static assets bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# CloudFront Function for Security Headers
resource "aws_cloudfront_function" "security_headers" {
  count = var.deployment_type == "ecs" && var.cdn_enabled ? 1 : 0
  
  name    = "${local.name_prefix}-security-headers"
  runtime = "cloudfront-js-1.0"
  comment = "Add security headers to responses"
  publish = true
  
  code = <<-EOT
    function handler(event) {
      var request = event.request;
      var headers = request.headers;
      
      // Add security headers
      headers['strict-transport-security'] = { value: 'max-age=31536000; includeSubdomains; preload' };
      headers['x-content-type-options'] = { value: 'nosniff' };
      headers['x-frame-options'] = { value: 'SAMEORIGIN' };
      headers['x-xss-protection'] = { value: '1; mode=block' };
      headers['referrer-policy'] = { value: 'strict-origin-when-cross-origin' };
      headers['permissions-policy'] = { value: 'accelerometer=(), camera=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(), usb=()' };
      
      return request;
    }
  EOT
}

################################################################################
# Data Sources
################################################################################

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

################################################################################
# Outputs
################################################################################

output "ecs_cluster_id" {
  description = "ECS cluster ID"
  value       = try(aws_ecs_cluster.frontend[0].id, null)
}

output "ecs_cluster_arn" {
  description = "ECS cluster ARN"
  value       = try(aws_ecs_cluster.frontend[0].arn, null)
}

output "alb_dns_name" {
  description = "ALB DNS name"
  value       = try(aws_lb.frontend[0].dns_name, null)
}

output "alb_zone_id" {
  description = "ALB zone ID for Route53"
  value       = try(aws_lb.frontend[0].zone_id, null)
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID"
  value       = try(aws_cloudfront_distribution.frontend[0].id, null)
}

output "cloudfront_domain_name" {
  description = "CloudFront domain name"
  value       = try(aws_cloudfront_distribution.frontend[0].domain_name, null)
}

output "service_discovery_namespace" {
  description = "Service discovery namespace"
  value       = try(aws_service_discovery_private_dns_namespace.frontend[0].name, null)
}

output "vercel_project_ids" {
  description = "Vercel project IDs"
  value       = { for k, v in vercel_project.frontend : k => v.id }
}

output "amplify_app_ids" {
  description = "Amplify app IDs"
  value       = { for k, v in aws_amplify_app.frontend : k => v.id }
}

output "amplify_default_domains" {
  description = "Amplify default domain names"
  value       = { for k, v in aws_amplify_app.frontend : k => v.default_domain }
}
