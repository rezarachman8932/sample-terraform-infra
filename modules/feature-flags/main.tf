################################################################################
# Knowledge Catalyst - Feature Flags Module
# Unleash Self-Hosted + LaunchDarkly Integration
# Multi-Tenant Feature Management with Gradual Rollouts
################################################################################

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.24"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
    postgresql = {
      source  = "cyrilgdn/postgresql"
      version = "~> 1.21"
    }
  }
}

################################################################################
# Local Variables
################################################################################

locals {
  name_prefix = "${var.project_name}-${var.environment}-${var.region_code}"
  
  common_tags = merge(var.tags, {
    Module    = "feature-flags"
    Component = "deployment-management"
    Terraform = "true"
  })
  
  # Pre-defined feature flag categories
  flag_categories = {
    release = {
      description = "Feature releases and rollouts"
      color       = "#2563eb"
    }
    experiment = {
      description = "A/B tests and experiments"
      color       = "#7c3aed"
    }
    ops = {
      description = "Operational toggles (kill switches)"
      color       = "#dc2626"
    }
    permission = {
      description = "Permission-based features"
      color       = "#16a34a"
    }
  }
  
  # Default feature flags for Knowledge Catalyst
  default_flags = {
    # Release flags
    "new-verification-flow" = {
      description = "New streamlined verification flow"
      type        = "release"
      enabled     = false
      strategies = [{
        name = "gradualRollout"
        parameters = {
          percentage = "0"
        }
      }]
    }
    "blockchain-v2" = {
      description = "Blockchain integration v2"
      type        = "release"
      enabled     = false
      strategies = [{
        name = "userWithId"
        parameters = {
          userIds = ""
        }
      }]
    }
    "ai-credential-analysis" = {
      description = "AI-powered credential analysis"
      type        = "release"
      enabled     = false
      strategies = [{
        name = "flexibleRollout"
        parameters = {
          rollout    = "0"
          stickiness = "userId"
        }
      }]
    }
    
    # Operational flags
    "maintenance-mode" = {
      description = "Enable maintenance mode"
      type        = "ops"
      enabled     = false
      strategies = [{
        name       = "default"
        parameters = {}
      }]
    }
    "rate-limiting-strict" = {
      description = "Enable strict rate limiting"
      type        = "ops"
      enabled     = true
      strategies = [{
        name       = "default"
        parameters = {}
      }]
    }
    "circuit-breaker-external" = {
      description = "Circuit breaker for external services"
      type        = "ops"
      enabled     = true
      strategies = [{
        name       = "default"
        parameters = {}
      }]
    }
    
    # Experiment flags
    "new-dashboard-layout" = {
      description = "A/B test for new dashboard layout"
      type        = "experiment"
      enabled     = false
      strategies = [{
        name = "flexibleRollout"
        parameters = {
          rollout    = "50"
          stickiness = "sessionId"
          groupId    = "dashboard-experiment"
        }
      }]
    }
    
    # Permission flags
    "enterprise-analytics" = {
      description = "Enterprise analytics features"
      type        = "permission"
      enabled     = true
      strategies = [{
        name = "userWithId"
        parameters = {
          userIds = ""
        }
      }]
    }
    "api-v3-access" = {
      description = "Access to API v3 endpoints"
      type        = "permission"
      enabled     = false
      strategies = [{
        name = "userWithId"
        parameters = {
          userIds = ""
        }
      }]
    }
  }
}

################################################################################
# Unleash Namespace
################################################################################

resource "kubernetes_namespace" "unleash" {
  metadata {
    name = "unleash"
    
    labels = {
      name                           = "unleash"
      "app.kubernetes.io/managed-by" = "terraform"
      "app.kubernetes.io/component"  = "feature-flags"
    }
  }
}

################################################################################
# Unleash PostgreSQL Database
################################################################################

resource "aws_db_subnet_group" "unleash" {
  name        = "${local.name_prefix}-unleash"
  description = "Subnet group for Unleash database"
  subnet_ids  = var.database_subnet_ids
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-unleash-db"
  })
}

resource "aws_security_group" "unleash_db" {
  name        = "${local.name_prefix}-unleash-db"
  description = "Security group for Unleash database"
  vpc_id      = var.vpc_id
  
  ingress {
    description     = "PostgreSQL from Unleash pods"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.unleash.id]
  }
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-unleash-db"
  })
}

resource "aws_db_instance" "unleash" {
  identifier = "${local.name_prefix}-unleash"
  
  engine               = "postgres"
  engine_version       = "16.1"
  instance_class       = var.environment == "production" ? "db.t3.medium" : "db.t3.micro"
  allocated_storage    = 20
  max_allocated_storage = 100
  storage_encrypted    = true
  kms_key_id           = var.kms_key_arn
  
  db_name  = "unleash"
  username = "unleash"
  password = random_password.unleash_db.result
  
  multi_az               = var.environment == "production"
  db_subnet_group_name   = aws_db_subnet_group.unleash.name
  vpc_security_group_ids = [aws_security_group.unleash_db.id]
  
  backup_retention_period = var.environment == "production" ? 7 : 1
  backup_window           = "03:00-04:00"
  maintenance_window      = "sun:04:00-sun:05:00"
  
  skip_final_snapshot       = var.environment != "production"
  final_snapshot_identifier = var.environment == "production" ? "${local.name_prefix}-unleash-final" : null
  deletion_protection       = var.environment == "production"
  
  performance_insights_enabled          = var.environment == "production"
  performance_insights_retention_period = var.environment == "production" ? 7 : 0
  
  tags = local.common_tags
}

resource "random_password" "unleash_db" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# Store database credentials in Secrets Manager
resource "aws_secretsmanager_secret" "unleash_db" {
  name        = "${local.name_prefix}/unleash/database"
  description = "Unleash database credentials"
  kms_key_id  = var.kms_key_arn
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "unleash_db" {
  secret_id = aws_secretsmanager_secret.unleash_db.id
  
  secret_string = jsonencode({
    username = aws_db_instance.unleash.username
    password = random_password.unleash_db.result
    host     = aws_db_instance.unleash.endpoint
    port     = 5432
    dbname   = aws_db_instance.unleash.db_name
    url      = "postgresql://${aws_db_instance.unleash.username}:${urlencode(random_password.unleash_db.result)}@${aws_db_instance.unleash.endpoint}/${aws_db_instance.unleash.db_name}"
  })
}

################################################################################
# Unleash Security Group
################################################################################

resource "aws_security_group" "unleash" {
  name        = "${local.name_prefix}-unleash"
  description = "Security group for Unleash pods"
  vpc_id      = var.vpc_id
  
  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-unleash"
  })
}

################################################################################
# Unleash Helm Deployment
################################################################################

resource "helm_release" "unleash" {
  name       = "unleash"
  repository = "https://docs.getunleash.io/helm-charts"
  chart      = "unleash"
  version    = var.unleash_helm_version
  namespace  = kubernetes_namespace.unleash.metadata[0].name
  
  values = [
    yamlencode({
      # Image configuration
      image = {
        repository = "unleashorg/unleash-server"
        tag        = var.unleash_version
        pullPolicy = "IfNotPresent"
      }
      
      # Replicas
      replicaCount = var.environment == "production" ? 3 : 1
      
      # Resource limits
      resources = {
        requests = {
          cpu    = var.environment == "production" ? "500m" : "100m"
          memory = var.environment == "production" ? "512Mi" : "256Mi"
        }
        limits = {
          cpu    = var.environment == "production" ? "1000m" : "500m"
          memory = var.environment == "production" ? "1Gi" : "512Mi"
        }
      }
      
      # Database configuration
      postgresql = {
        enabled = false  # Using external RDS
      }
      
      existingSecret = kubernetes_secret.unleash_env.metadata[0].name
      
      # Environment variables
      env = [
        {
          name  = "LOG_LEVEL"
          value = var.environment == "production" ? "info" : "debug"
        },
        {
          name  = "UNLEASH_URL"
          value = "https://${var.unleash_domain}"
        },
        {
          name  = "INIT_FRONTEND_API_TOKENS"
          value = "default:development.unleash-insecure-frontend-api-token"
        },
        {
          name  = "INIT_CLIENT_API_TOKENS"
          value = "default:development.unleash-insecure-api-token"
        }
      ]
      
      # Service configuration
      service = {
        type = "ClusterIP"
        port = 4242
      }
      
      # Ingress configuration
      ingress = {
        enabled = true
        className = "nginx"
        annotations = {
          "cert-manager.io/cluster-issuer"              = "letsencrypt-prod"
          "nginx.ingress.kubernetes.io/ssl-redirect"    = "true"
          "nginx.ingress.kubernetes.io/proxy-body-size" = "50m"
        }
        hosts = [
          {
            host = var.unleash_domain
            paths = [
              {
                path     = "/"
                pathType = "Prefix"
              }
            ]
          }
        ]
        tls = [
          {
            secretName = "unleash-tls"
            hosts      = [var.unleash_domain]
          }
        ]
      }
      
      # Liveness and readiness probes
      livenessProbe = {
        httpGet = {
          path = "/health"
          port = "http"
        }
        initialDelaySeconds = 30
        periodSeconds       = 10
      }
      
      readinessProbe = {
        httpGet = {
          path = "/health"
          port = "http"
        }
        initialDelaySeconds = 10
        periodSeconds       = 5
      }
      
      # Pod disruption budget
      podDisruptionBudget = {
        enabled        = var.environment == "production"
        minAvailable   = 1
      }
      
      # Service account
      serviceAccount = {
        create = true
        annotations = {
          "eks.amazonaws.com/role-arn" = aws_iam_role.unleash.arn
        }
      }
      
      # Affinity for production
      affinity = var.environment == "production" ? {
        podAntiAffinity = {
          preferredDuringSchedulingIgnoredDuringExecution = [
            {
              weight = 100
              podAffinityTerm = {
                labelSelector = {
                  matchExpressions = [
                    {
                      key      = "app.kubernetes.io/name"
                      operator = "In"
                      values   = ["unleash"]
                    }
                  ]
                }
                topologyKey = "kubernetes.io/hostname"
              }
            }
          ]
        }
      } : {}
    })
  ]
  
  depends_on = [
    kubernetes_namespace.unleash,
    kubernetes_secret.unleash_env,
    aws_db_instance.unleash
  ]
}

# Unleash environment secrets
resource "kubernetes_secret" "unleash_env" {
  metadata {
    name      = "unleash-env"
    namespace = kubernetes_namespace.unleash.metadata[0].name
  }
  
  data = {
    DATABASE_URL      = "postgresql://${aws_db_instance.unleash.username}:${random_password.unleash_db.result}@${aws_db_instance.unleash.endpoint}/${aws_db_instance.unleash.db_name}?ssl=true"
    DATABASE_SSL      = "true"
    UNLEASH_SECRET    = random_password.unleash_admin.result
    ADMIN_ADMIN_TOKEN = random_password.unleash_admin_token.result
  }
}

resource "random_password" "unleash_admin" {
  length  = 64
  special = false
}

resource "random_password" "unleash_admin_token" {
  length  = 64
  special = false
}

################################################################################
# Unleash IAM Role
################################################################################

resource "aws_iam_role" "unleash" {
  name = "${local.name_prefix}-unleash"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = var.oidc_provider_arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${var.oidc_provider}:aud" = "sts.amazonaws.com"
            "${var.oidc_provider}:sub" = "system:serviceaccount:unleash:unleash"
          }
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "unleash" {
  name = "unleash-permissions"
  role = aws_iam_role.unleash.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = [
          aws_secretsmanager_secret.unleash_db.arn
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

################################################################################
# Unleash Proxy (Edge for Client-Side SDKs)
################################################################################

resource "helm_release" "unleash_proxy" {
  count = var.deploy_unleash_proxy ? 1 : 0
  
  name       = "unleash-proxy"
  repository = "https://docs.getunleash.io/helm-charts"
  chart      = "unleash-proxy"
  version    = var.unleash_proxy_helm_version
  namespace  = kubernetes_namespace.unleash.metadata[0].name
  
  values = [
    yamlencode({
      replicaCount = var.environment == "production" ? 3 : 1
      
      image = {
        repository = "unleashorg/unleash-proxy"
        tag        = var.unleash_proxy_version
      }
      
      resources = {
        requests = {
          cpu    = "50m"
          memory = "64Mi"
        }
        limits = {
          cpu    = "200m"
          memory = "128Mi"
        }
      }
      
      env = [
        {
          name  = "UNLEASH_PROXY_CLIENT_KEYS"
          value = random_password.unleash_proxy_client_key.result
        },
        {
          name  = "UNLEASH_URL"
          value = "http://unleash.unleash.svc.cluster.local:4242/api"
        },
        {
          name  = "UNLEASH_API_TOKEN"
          valueFrom = {
            secretKeyRef = {
              name = kubernetes_secret.unleash_env.metadata[0].name
              key  = "ADMIN_ADMIN_TOKEN"
            }
          }
        }
      ]
      
      service = {
        type = "ClusterIP"
        port = 3000
      }
      
      ingress = {
        enabled   = true
        className = "nginx"
        annotations = {
          "cert-manager.io/cluster-issuer" = "letsencrypt-prod"
        }
        hosts = [
          {
            host = "proxy.${var.unleash_domain}"
            paths = [
              {
                path     = "/"
                pathType = "Prefix"
              }
            ]
          }
        ]
        tls = [
          {
            secretName = "unleash-proxy-tls"
            hosts      = ["proxy.${var.unleash_domain}"]
          }
        ]
      }
      
      autoscaling = {
        enabled                        = var.environment == "production"
        minReplicas                    = 2
        maxReplicas                    = 10
        targetCPUUtilizationPercentage = 70
      }
    })
  ]
  
  depends_on = [helm_release.unleash]
}

resource "random_password" "unleash_proxy_client_key" {
  length  = 64
  special = false
}

################################################################################
# API Tokens for Different Environments/Projects
################################################################################

resource "kubernetes_secret" "unleash_tokens" {
  metadata {
    name      = "unleash-api-tokens"
    namespace = kubernetes_namespace.unleash.metadata[0].name
  }
  
  data = {
    admin_token        = random_password.unleash_admin_token.result
    frontend_api_token = random_password.unleash_frontend_token.result
    client_api_token   = random_password.unleash_client_token.result
    proxy_client_key   = random_password.unleash_proxy_client_key.result
  }
}

resource "random_password" "unleash_frontend_token" {
  length  = 64
  special = false
}

resource "random_password" "unleash_client_token" {
  length  = 64
  special = false
}

# Store tokens in Secrets Manager for application access
resource "aws_secretsmanager_secret" "unleash_tokens" {
  name        = "${local.name_prefix}/unleash/api-tokens"
  description = "Unleash API tokens"
  kms_key_id  = var.kms_key_arn
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "unleash_tokens" {
  secret_id = aws_secretsmanager_secret.unleash_tokens.id
  
  secret_string = jsonencode({
    unleash_url             = "https://${var.unleash_domain}/api"
    unleash_proxy_url       = var.deploy_unleash_proxy ? "https://proxy.${var.unleash_domain}" : null
    admin_token             = random_password.unleash_admin_token.result
    frontend_api_token      = random_password.unleash_frontend_token.result
    client_api_token        = random_password.unleash_client_token.result
    proxy_client_key        = random_password.unleash_proxy_client_key.result
    app_name                = var.project_name
    environment             = var.environment
    refresh_interval        = 15
    metrics_interval        = 60
  })
}

################################################################################
# External Secrets for Application Integration
################################################################################

resource "kubernetes_manifest" "unleash_external_secret" {
  count = var.deploy_external_secrets ? 1 : 0
  
  manifest = {
    apiVersion = "external-secrets.io/v1beta1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "unleash-config"
      namespace = "kc-system"
    }
    spec = {
      refreshInterval = "1h"
      secretStoreRef = {
        name = "aws-secrets-manager"
        kind = "ClusterSecretStore"
      }
      target = {
        name           = "unleash-config"
        creationPolicy = "Owner"
      }
      data = [
        {
          secretKey = "UNLEASH_URL"
          remoteRef = {
            key      = aws_secretsmanager_secret.unleash_tokens.name
            property = "unleash_url"
          }
        },
        {
          secretKey = "UNLEASH_API_TOKEN"
          remoteRef = {
            key      = aws_secretsmanager_secret.unleash_tokens.name
            property = "client_api_token"
          }
        },
        {
          secretKey = "UNLEASH_APP_NAME"
          remoteRef = {
            key      = aws_secretsmanager_secret.unleash_tokens.name
            property = "app_name"
          }
        },
        {
          secretKey = "UNLEASH_ENVIRONMENT"
          remoteRef = {
            key      = aws_secretsmanager_secret.unleash_tokens.name
            property = "environment"
          }
        }
      ]
    }
  }
  
  depends_on = [aws_secretsmanager_secret_version.unleash_tokens]
}

################################################################################
# Monitoring and Metrics
################################################################################

resource "kubernetes_manifest" "unleash_service_monitor" {
  count = var.enable_monitoring ? 1 : 0
  
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "ServiceMonitor"
    metadata = {
      name      = "unleash"
      namespace = kubernetes_namespace.unleash.metadata[0].name
      labels = {
        "app.kubernetes.io/name" = "unleash"
      }
    }
    spec = {
      selector = {
        matchLabels = {
          "app.kubernetes.io/name" = "unleash"
        }
      }
      endpoints = [
        {
          port     = "http"
          path     = "/internal-backstage/prometheus"
          interval = "30s"
        }
      ]
    }
  }
  
  depends_on = [helm_release.unleash]
}

# Grafana Dashboard ConfigMap
resource "kubernetes_config_map" "unleash_dashboard" {
  count = var.enable_monitoring ? 1 : 0
  
  metadata {
    name      = "unleash-dashboard"
    namespace = "monitoring"
    labels = {
      grafana_dashboard = "1"
    }
  }
  
  data = {
    "unleash-dashboard.json" = jsonencode({
      annotations = {
        list = []
      }
      editable  = true
      fiscalYearStartMonth = 0
      graphTooltip = 0
      id = null
      links = []
      panels = [
        {
          title = "Feature Flag Evaluations"
          type  = "graph"
          gridPos = {
            h = 8
            w = 12
            x = 0
            y = 0
          }
          targets = [
            {
              expr         = "rate(unleash_feature_toggle_evaluations_total[5m])"
              legendFormat = "{{toggle_name}}"
            }
          ]
        },
        {
          title = "Active Connections"
          type  = "stat"
          gridPos = {
            h = 4
            w = 6
            x = 12
            y = 0
          }
          targets = [
            {
              expr = "unleash_client_apps_total"
            }
          ]
        },
        {
          title = "Feature Toggles by State"
          type  = "piechart"
          gridPos = {
            h = 8
            w = 6
            x = 18
            y = 0
          }
          targets = [
            {
              expr = "unleash_feature_toggles_total"
            }
          ]
        }
      ]
      schemaVersion = 38
      tags = ["unleash", "feature-flags"]
      templating = {
        list = []
      }
      time = {
        from = "now-6h"
        to   = "now"
      }
      timepicker = {}
      timezone   = "browser"
      title      = "Unleash Feature Flags"
      uid        = "unleash-dashboard"
      version    = 1
    })
  }
}

################################################################################
# Alerting Rules
################################################################################

resource "kubernetes_manifest" "unleash_prometheus_rules" {
  count = var.enable_monitoring ? 1 : 0
  
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "PrometheusRule"
    metadata = {
      name      = "unleash-alerts"
      namespace = kubernetes_namespace.unleash.metadata[0].name
      labels = {
        "app.kubernetes.io/name" = "unleash"
      }
    }
    spec = {
      groups = [
        {
          name = "unleash.rules"
          rules = [
            {
              alert = "UnleashHighErrorRate"
              expr  = "rate(unleash_request_errors_total[5m]) > 0.1"
              for   = "5m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Unleash high error rate"
                description = "Unleash is experiencing {{ $value }} errors per second"
              }
            },
            {
              alert = "UnleashClientDisconnected"
              expr  = "changes(unleash_client_apps_total[10m]) < -1"
              for   = "5m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Unleash client disconnections"
                description = "Multiple Unleash clients have disconnected"
              }
            },
            {
              alert = "UnleashDatabaseConnectionError"
              expr  = "unleash_db_pool_pending > 10"
              for   = "2m"
              labels = {
                severity = "critical"
              }
              annotations = {
                summary     = "Unleash database connection issues"
                description = "Unleash has {{ $value }} pending database connections"
              }
            }
          ]
        }
      ]
    }
  }
  
  depends_on = [helm_release.unleash]
}

################################################################################
# SDK Configuration Generator (ConfigMap for applications)
################################################################################

resource "kubernetes_config_map" "unleash_sdk_config" {
  metadata {
    name      = "unleash-sdk-config"
    namespace = "kc-system"
  }
  
  data = {
    "config.json" = jsonencode({
      unleash = {
        url         = "https://${var.unleash_domain}/api"
        proxyUrl    = var.deploy_unleash_proxy ? "https://proxy.${var.unleash_domain}" : null
        appName     = var.project_name
        environment = var.environment
        
        # SDK configurations for different platforms
        nodejs = {
          refreshInterval = 15000
          metricsInterval = 60000
          strategies      = ["default", "gradualRollout", "flexibleRollout", "userWithId", "remoteAddress"]
        }
        
        browser = {
          refreshInterval   = 30
          impressionDataAll = true
        }
        
        go = {
          refreshInterval = "15s"
          metricsInterval = "60s"
        }
      }
      
      featureFlags = {
        categories = local.flag_categories
        defaults   = local.default_flags
      }
    })
    
    "nodejs-example.js" = <<-EOT
      const { Unleash } = require('unleash-client');
      
      const unleash = new Unleash({
        url: process.env.UNLEASH_URL,
        appName: process.env.UNLEASH_APP_NAME,
        customHeaders: { Authorization: process.env.UNLEASH_API_TOKEN },
        refreshInterval: 15000,
        metricsInterval: 60000,
      });
      
      unleash.on('synchronized', () => {
        console.log('Unleash client synchronized');
      });
      
      unleash.on('error', console.error);
      
      // Check feature
      const isEnabled = unleash.isEnabled('new-verification-flow', { userId: 'user-123' });
      
      // Get variant
      const variant = unleash.getVariant('new-dashboard-layout', { userId: 'user-123' });
    EOT
    
    "react-example.jsx" = <<-EOT
      import { FlagProvider, useFlag, useVariant } from '@unleash/proxy-client-react';
      
      const config = {
        url: process.env.REACT_APP_UNLEASH_PROXY_URL,
        clientKey: process.env.REACT_APP_UNLEASH_CLIENT_KEY,
        refreshInterval: 30,
        appName: 'kc-portal',
        environment: process.env.REACT_APP_ENVIRONMENT,
      };
      
      function App() {
        return (
          <FlagProvider config={config}>
            <Dashboard />
          </FlagProvider>
        );
      }
      
      function Dashboard() {
        const newLayoutEnabled = useFlag('new-dashboard-layout');
        const variant = useVariant('new-dashboard-layout');
        
        return newLayoutEnabled ? <NewDashboard variant={variant} /> : <OldDashboard />;
      }
    EOT
  }
}

################################################################################
# Outputs
################################################################################

output "unleash_url" {
  description = "Unleash server URL"
  value       = "https://${var.unleash_domain}"
}

output "unleash_proxy_url" {
  description = "Unleash proxy URL for client-side SDKs"
  value       = var.deploy_unleash_proxy ? "https://proxy.${var.unleash_domain}" : null
}

output "unleash_api_secret_arn" {
  description = "Secrets Manager ARN for Unleash API tokens"
  value       = aws_secretsmanager_secret.unleash_tokens.arn
}

output "unleash_database_endpoint" {
  description = "Unleash database endpoint"
  value       = aws_db_instance.unleash.endpoint
}

output "unleash_namespace" {
  description = "Kubernetes namespace for Unleash"
  value       = kubernetes_namespace.unleash.metadata[0].name
}

output "unleash_service_name" {
  description = "Unleash Kubernetes service name"
  value       = "unleash.unleash.svc.cluster.local"
}
