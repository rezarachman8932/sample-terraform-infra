# =============================================================================
# Monitoring Module - Observability Stack
# =============================================================================
# Prometheus for metrics collection
# Grafana for visualization
# AlertManager for alerting
# CloudWatch integration
# X-Ray for distributed tracing
# =============================================================================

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

variable "cluster_name" {
  type = string
}

variable "oidc_provider_arn" {
  type = string
}

variable "oidc_provider_url" {
  type = string
}

variable "monitoring_namespace" {
  type    = string
  default = "monitoring"
}

variable "monitoring_config" {
  type = object({
    enable_prometheus    = bool
    enable_grafana      = bool
    enable_datadog      = bool
    enable_xray         = bool
    retention_days      = number
    alert_channels      = list(string)
  })
}

variable "slack_webhook_url" {
  type      = string
  default   = ""
  sensitive = true
}

variable "pagerduty_integration_key" {
  type      = string
  default   = ""
  sensitive = true
}

variable "grafana_admin_password" {
  type      = string
  default   = ""
  sensitive = true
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
    Module      = "monitoring"
    Environment = var.environment
    Region      = var.region_code
  })
  
  oidc_provider_id = replace(var.oidc_provider_url, "https://", "")
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# =============================================================================
# IAM Role for Prometheus (CloudWatch metrics)
# =============================================================================
resource "aws_iam_role" "prometheus" {
  count = var.monitoring_config.enable_prometheus ? 1 : 0
  
  name = "${local.name_prefix}-prometheus-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = var.oidc_provider_arn
      }
      Condition = {
        StringEquals = {
          "${local.oidc_provider_id}:sub" = "system:serviceaccount:${var.monitoring_namespace}:prometheus"
          "${local.oidc_provider_id}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "prometheus_cloudwatch" {
  count = var.monitoring_config.enable_prometheus ? 1 : 0
  
  name = "${local.name_prefix}-prometheus-cloudwatch-policy"
  role = aws_iam_role.prometheus[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "cloudwatch:PutMetricData",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:GetMetricData",
          "cloudwatch:ListMetrics"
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
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeVolumes",
          "ec2:DescribeRegions"
        ]
        Resource = "*"
      }
    ]
  })
}

# =============================================================================
# Prometheus Operator Stack (kube-prometheus-stack)
# =============================================================================
resource "helm_release" "prometheus_stack" {
  count = var.monitoring_config.enable_prometheus ? 1 : 0
  
  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = "55.5.0"
  namespace  = var.monitoring_namespace
  
  timeout = 900
  
  values = [yamlencode({
    fullnameOverride = "prometheus"
    
    # Global settings
    global = {
      rbac = {
        create = true
      }
    }
    
    # Prometheus
    prometheus = {
      enabled = true
      serviceAccount = {
        create = true
        name   = "prometheus"
        annotations = var.monitoring_config.enable_prometheus ? {
          "eks.amazonaws.com/role-arn" = aws_iam_role.prometheus[0].arn
        } : {}
      }
      
      prometheusSpec = {
        retention         = "${var.monitoring_config.retention_days}d"
        retentionSize     = "50GB"
        replicas          = var.environment == "production" ? 2 : 1
        
        storageSpec = {
          volumeClaimTemplate = {
            spec = {
              storageClassName = "gp3"
              accessModes      = ["ReadWriteOnce"]
              resources = {
                requests = {
                  storage = "100Gi"
                }
              }
            }
          }
        }
        
        resources = {
          requests = {
            memory = "2Gi"
            cpu    = "500m"
          }
          limits = {
            memory = "4Gi"
            cpu    = "2000m"
          }
        }
        
        # Service monitors for auto-discovery
        serviceMonitorSelectorNilUsesHelmValues = false
        serviceMonitorSelector = {}
        serviceMonitorNamespaceSelector = {}
        
        # Pod monitors
        podMonitorSelectorNilUsesHelmValues = false
        podMonitorSelector = {}
        podMonitorNamespaceSelector = {}
        
        # Additional scrape configs for MSK, RDS, etc.
        additionalScrapeConfigs = [
          {
            job_name = "kubernetes-pods"
            kubernetes_sd_configs = [{
              role = "pod"
            }]
            relabel_configs = [
              {
                source_labels = ["__meta_kubernetes_pod_annotation_prometheus_io_scrape"]
                action        = "keep"
                regex         = "true"
              },
              {
                source_labels = ["__meta_kubernetes_pod_annotation_prometheus_io_path"]
                action        = "replace"
                target_label  = "__metrics_path__"
                regex         = "(.+)"
              },
              {
                source_labels = ["__address__", "__meta_kubernetes_pod_annotation_prometheus_io_port"]
                action        = "replace"
                regex         = "([^:]+)(?::\\d+)?;(\\d+)"
                replacement   = "$1:$2"
                target_label  = "__address__"
              }
            ]
          }
        ]
      }
    }
    
    # Grafana
    grafana = {
      enabled = var.monitoring_config.enable_grafana
      adminPassword = var.grafana_admin_password != "" ? var.grafana_admin_password : null
      
      replicas = var.environment == "production" ? 2 : 1
      
      persistence = {
        enabled          = true
        storageClassName = "gp3"
        size             = "20Gi"
      }
      
      resources = {
        requests = {
          memory = "512Mi"
          cpu    = "250m"
        }
        limits = {
          memory = "1Gi"
          cpu    = "500m"
        }
      }
      
      service = {
        type = "ClusterIP"
      }
      
      ingress = {
        enabled = true
        ingressClassName = "nginx"
        annotations = {
          "cert-manager.io/cluster-issuer" = "letsencrypt-prod"
          "nginx.ingress.kubernetes.io/ssl-redirect" = "true"
        }
        hosts = ["grafana.${var.project_name}.internal"]
        tls = [{
          secretName = "grafana-tls"
          hosts      = ["grafana.${var.project_name}.internal"]
        }]
      }
      
      # Data sources
      additionalDataSources = [
        {
          name      = "CloudWatch"
          type      = "cloudwatch"
          access    = "proxy"
          isDefault = false
          jsonData = {
            authType      = "default"
            defaultRegion = data.aws_region.current.name
          }
        },
        {
          name      = "Loki"
          type      = "loki"
          access    = "proxy"
          url       = "http://loki-gateway.logging:80"
          isDefault = false
        }
      ]
      
      # Dashboards
      dashboardProviders = {
        "dashboardproviders.yaml" = {
          apiVersion = 1
          providers = [{
            name            = "default"
            orgId           = 1
            folder          = ""
            type            = "file"
            disableDeletion = false
            editable        = true
            options = {
              path = "/var/lib/grafana/dashboards/default"
            }
          }]
        }
      }
      
      dashboards = {
        default = {
          kubernetes-cluster = {
            gnetId     = 6417
            revision   = 1
            datasource = "Prometheus"
          }
          kubernetes-deployment = {
            gnetId     = 8588
            revision   = 1
            datasource = "Prometheus"
          }
          nginx-ingress = {
            gnetId     = 9614
            revision   = 1
            datasource = "Prometheus"
          }
          postgresql = {
            gnetId     = 9628
            revision   = 7
            datasource = "Prometheus"
          }
          kafka = {
            gnetId     = 7589
            revision   = 5
            datasource = "Prometheus"
          }
        }
      }
      
      sidecar = {
        dashboards = {
          enabled         = true
          searchNamespace = "ALL"
          label           = "grafana_dashboard"
          labelValue      = "1"
        }
      }
    }
    
    # Alertmanager
    alertmanager = {
      enabled = true
      
      alertmanagerSpec = {
        replicas = var.environment == "production" ? 3 : 1
        
        storage = {
          volumeClaimTemplate = {
            spec = {
              storageClassName = "gp3"
              accessModes      = ["ReadWriteOnce"]
              resources = {
                requests = {
                  storage = "10Gi"
                }
              }
            }
          }
        }
        
        resources = {
          requests = {
            memory = "256Mi"
            cpu    = "100m"
          }
          limits = {
            memory = "512Mi"
            cpu    = "200m"
          }
        }
      }
      
      config = {
        global = {
          resolve_timeout = "5m"
        }
        
        route = {
          group_by        = ["alertname", "namespace", "severity"]
          group_wait      = "30s"
          group_interval  = "5m"
          repeat_interval = "4h"
          receiver        = "default-receiver"
          
          routes = [
            {
              match = {
                severity = "critical"
              }
              receiver        = "critical-receiver"
              repeat_interval = "1h"
            },
            {
              match = {
                severity = "warning"
              }
              receiver        = "warning-receiver"
              repeat_interval = "4h"
            }
          ]
        }
        
        receivers = concat(
          [{
            name = "default-receiver"
          }],
          var.slack_webhook_url != "" ? [{
            name = "critical-receiver"
            slack_configs = [{
              api_url = var.slack_webhook_url
              channel = "#alerts-critical"
              title   = "{{ .GroupLabels.alertname }}"
              text    = "{{ range .Alerts }}{{ .Annotations.description }}{{ end }}"
            }]
          }] : [{
            name = "critical-receiver"
          }],
          var.slack_webhook_url != "" ? [{
            name = "warning-receiver"
            slack_configs = [{
              api_url = var.slack_webhook_url
              channel = "#alerts-warning"
              title   = "{{ .GroupLabels.alertname }}"
              text    = "{{ range .Alerts }}{{ .Annotations.description }}{{ end }}"
            }]
          }] : [{
            name = "warning-receiver"
          }]
        )
        
        inhibit_rules = [{
          source_match = {
            severity = "critical"
          }
          target_match = {
            severity = "warning"
          }
          equal = ["alertname", "namespace"]
        }]
      }
    }
    
    # Node Exporter
    nodeExporter = {
      enabled = true
    }
    
    # Kube State Metrics
    kubeStateMetrics = {
      enabled = true
    }
    
    # Prometheus rules
    defaultRules = {
      create = true
      rules = {
        alertmanager                  = true
        etcd                         = true
        configReloaders              = true
        general                      = true
        k8s                          = true
        kubeApiserverAvailability    = true
        kubeApiserverBurnrate        = true
        kubeApiserverHistogram       = true
        kubeApiserverSlos            = true
        kubelet                      = true
        kubeProxy                    = true
        kubePrometheusGeneral        = true
        kubePrometheusNodeRecording  = true
        kubernetesApps               = true
        kubernetesResources          = true
        kubernetesStorage            = true
        kubernetesSystem             = true
        kubeSchedulerAlerting        = true
        kubeSchedulerRecording       = true
        kubeStateMetrics             = true
        network                      = true
        node                         = true
        nodeExporterAlerting         = true
        nodeExporterRecording        = true
        prometheus                   = true
        prometheusOperator           = true
      }
    }
  })]
  
  depends_on = [aws_iam_role.prometheus]
}

# =============================================================================
# Custom Alerting Rules
# =============================================================================
resource "kubernetes_manifest" "custom_alerts" {
  count = var.monitoring_config.enable_prometheus ? 1 : 0
  
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "PrometheusRule"
    metadata = {
      name      = "custom-alerts"
      namespace = var.monitoring_namespace
      labels = {
        release = "kube-prometheus-stack"
      }
    }
    spec = {
      groups = [
        {
          name = "application.rules"
          rules = [
            {
              alert = "HighErrorRate"
              expr  = "sum(rate(http_requests_total{status=~\"5..\"}[5m])) / sum(rate(http_requests_total[5m])) > 0.05"
              for   = "5m"
              labels = {
                severity = "critical"
              }
              annotations = {
                summary     = "High error rate detected"
                description = "Error rate is above 5% for more than 5 minutes"
              }
            },
            {
              alert = "HighLatency"
              expr  = "histogram_quantile(0.99, sum(rate(http_request_duration_seconds_bucket[5m])) by (le)) > 1"
              for   = "5m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "High latency detected"
                description = "99th percentile latency is above 1 second"
              }
            },
            {
              alert = "PodCrashLooping"
              expr  = "increase(kube_pod_container_status_restarts_total[1h]) > 5"
              for   = "5m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Pod is crash looping"
                description = "Pod {{ $labels.namespace }}/{{ $labels.pod }} has restarted more than 5 times in the last hour"
              }
            },
            {
              alert = "KafkaConsumerLag"
              expr  = "kafka_consumer_group_lag > 10000"
              for   = "10m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Kafka consumer lag is high"
                description = "Consumer group {{ $labels.consumer_group }} has a lag of {{ $value }}"
              }
            },
            {
              alert = "PostgreSQLHighConnections"
              expr  = "pg_stat_activity_count / pg_settings_max_connections > 0.8"
              for   = "5m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "PostgreSQL connection count is high"
                description = "PostgreSQL is using more than 80% of max connections"
              }
            },
            {
              alert = "TenantQuotaExceeded"
              expr  = "tenant_resource_usage_percent > 90"
              for   = "15m"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Tenant resource quota nearly exceeded"
                description = "Tenant {{ $labels.tenant_id }} is using more than 90% of allocated resources"
              }
            }
          ]
        },
        {
          name = "infrastructure.rules"
          rules = [
            {
              alert = "NodeMemoryPressure"
              expr  = "(node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) < 0.1"
              for   = "5m"
              labels = {
                severity = "critical"
              }
              annotations = {
                summary     = "Node memory pressure"
                description = "Node {{ $labels.node }} has less than 10% memory available"
              }
            },
            {
              alert = "NodeDiskPressure"
              expr  = "(node_filesystem_avail_bytes{fstype!~\"tmpfs|overlay\"} / node_filesystem_size_bytes{fstype!~\"tmpfs|overlay\"}) < 0.1"
              for   = "5m"
              labels = {
                severity = "critical"
              }
              annotations = {
                summary     = "Node disk pressure"
                description = "Node {{ $labels.node }} has less than 10% disk space available"
              }
            },
            {
              alert = "CertificateExpiringSoon"
              expr  = "(certmanager_certificate_expiration_timestamp_seconds - time()) / 86400 < 14"
              for   = "1h"
              labels = {
                severity = "warning"
              }
              annotations = {
                summary     = "Certificate expiring soon"
                description = "Certificate {{ $labels.name }} in namespace {{ $labels.namespace }} expires in less than 14 days"
              }
            }
          ]
        }
      ]
    }
  }
  
  depends_on = [helm_release.prometheus_stack]
}

# =============================================================================
# CloudWatch Container Insights
# =============================================================================
resource "aws_cloudwatch_log_group" "container_insights" {
  name              = "/aws/containerinsights/${var.cluster_name}/performance"
  retention_in_days = var.monitoring_config.retention_days
  
  tags = local.common_tags
}

resource "aws_cloudwatch_log_group" "application_logs" {
  name              = "/aws/containerinsights/${var.cluster_name}/application"
  retention_in_days = var.monitoring_config.retention_days
  
  tags = local.common_tags
}

# =============================================================================
# AWS X-Ray (Distributed Tracing)
# =============================================================================
resource "aws_iam_role" "xray" {
  count = var.monitoring_config.enable_xray ? 1 : 0
  
  name = "${local.name_prefix}-xray-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = {
        Federated = var.oidc_provider_arn
      }
      Condition = {
        StringEquals = {
          "${local.oidc_provider_id}:sub" = "system:serviceaccount:${var.monitoring_namespace}:xray-daemon"
          "${local.oidc_provider_id}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "xray" {
  count = var.monitoring_config.enable_xray ? 1 : 0
  
  role       = aws_iam_role.xray[0].name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# =============================================================================
# Outputs
# =============================================================================
output "prometheus_role_arn" {
  description = "Prometheus IAM role ARN"
  value       = var.monitoring_config.enable_prometheus ? aws_iam_role.prometheus[0].arn : null
}

output "grafana_url" {
  description = "Grafana URL"
  value       = var.monitoring_config.enable_grafana ? "https://grafana.${var.project_name}.internal" : null
}

output "alertmanager_url" {
  description = "Alertmanager URL"
  value       = var.monitoring_config.enable_prometheus ? "http://prometheus-alertmanager.${var.monitoring_namespace}:9093" : null
}

output "prometheus_url" {
  description = "Prometheus URL"
  value       = var.monitoring_config.enable_prometheus ? "http://prometheus-prometheus.${var.monitoring_namespace}:9090" : null
}

output "cloudwatch_log_groups" {
  description = "CloudWatch log group names"
  value = {
    container_insights = aws_cloudwatch_log_group.container_insights.name
    application_logs   = aws_cloudwatch_log_group.application_logs.name
  }
}

output "xray_role_arn" {
  description = "X-Ray daemon IAM role ARN"
  value       = var.monitoring_config.enable_xray ? aws_iam_role.xray[0].arn : null
}
