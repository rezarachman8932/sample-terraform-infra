################################################################################
# Knowledge Catalyst - Secrets Management Module
# HashiCorp Vault + AWS Secrets Manager Integration
# Enterprise Secret Management with Multi-Tenant Isolation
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
    vault = {
      source  = "hashicorp/vault"
      version = "~> 3.23"
    }
  }
}

################################################################################
# Local Variables
################################################################################

locals {
  name_prefix = "${var.project_name}-${var.environment}-${var.region_code}"
  
  common_tags = merge(var.tags, {
    Module    = "secrets"
    Component = "security"
    Terraform = "true"
  })
  
  # Secret categories for organization
  secret_categories = {
    database = {
      path_prefix = "database"
      description = "Database credentials and connection strings"
    }
    api = {
      path_prefix = "api"
      description = "API keys and tokens"
    }
    encryption = {
      path_prefix = "encryption"
      description = "Encryption keys and certificates"
    }
    integration = {
      path_prefix = "integration"
      description = "Third-party service credentials"
    }
    tenant = {
      path_prefix = "tenant"
      description = "Tenant-specific secrets"
    }
  }
}

################################################################################
# AWS KMS Keys for Encryption
################################################################################

# Master KMS Key for secrets encryption
resource "aws_kms_key" "secrets" {
  description             = "${local.name_prefix} - Secrets encryption key"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  multi_region            = var.multi_region_kms
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow Secrets Manager"
        Effect = "Allow"
        Principal = {
          Service = "secretsmanager.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:CallerAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid    = "Allow ECS Tasks"
        Effect = "Allow"
        Principal = {
          AWS = var.ecs_task_role_arns
        }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey*"
        ]
        Resource = "*"
      },
      {
        Sid    = "Allow Kubernetes Service Accounts"
        Effect = "Allow"
        Principal = {
          AWS = var.k8s_service_account_role_arns
        }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey*"
        ]
        Resource = "*"
      }
    ]
  })
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-secrets-key"
  })
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/${local.name_prefix}-secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

################################################################################
# AWS Secrets Manager - Core Secrets
################################################################################

# Database Master Credentials
resource "aws_secretsmanager_secret" "database_master" {
  name        = "${local.name_prefix}/database/master"
  description = "PostgreSQL master database credentials"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  replica {
    region     = var.dr_region
    kms_key_id = var.dr_kms_key_arn
  }
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "database_master" {
  secret_id = aws_secretsmanager_secret.database_master.id
  
  secret_string = jsonencode({
    username             = var.database_credentials.username
    password             = var.database_credentials.password
    engine               = "postgres"
    host                 = var.database_credentials.host
    port                 = 5432
    dbname               = var.database_credentials.dbname
    dbClusterIdentifier  = var.database_credentials.cluster_identifier
  })
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# Database Application Credentials
resource "aws_secretsmanager_secret" "database_app" {
  name        = "${local.name_prefix}/database/application"
  description = "PostgreSQL application user credentials"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_rotation" "database_app" {
  count = var.enable_secret_rotation ? 1 : 0
  
  secret_id           = aws_secretsmanager_secret.database_app.id
  rotation_lambda_arn = aws_lambda_function.secret_rotation[0].arn
  
  rotation_rules {
    automatically_after_days = var.rotation_days
    schedule_expression      = "rate(${var.rotation_days} days)"
  }
}

# Kafka SCRAM Credentials
resource "aws_secretsmanager_secret" "kafka_scram" {
  name        = "${local.name_prefix}/messaging/kafka-scram"
  description = "Kafka SASL/SCRAM credentials"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "kafka_scram" {
  secret_id = aws_secretsmanager_secret.kafka_scram.id
  
  secret_string = jsonencode({
    username = var.kafka_credentials.username
    password = var.kafka_credentials.password
  })
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# RabbitMQ Credentials
resource "aws_secretsmanager_secret" "rabbitmq" {
  name        = "${local.name_prefix}/messaging/rabbitmq"
  description = "RabbitMQ admin credentials"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = local.common_tags
}

# API Keys Secret
resource "aws_secretsmanager_secret" "api_keys" {
  name        = "${local.name_prefix}/api/keys"
  description = "Internal API keys and tokens"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "api_keys" {
  secret_id = aws_secretsmanager_secret.api_keys.id
  
  secret_string = jsonencode({
    jwt_secret              = var.api_keys.jwt_secret
    api_gateway_key         = var.api_keys.api_gateway_key
    webhook_signing_secret  = var.api_keys.webhook_signing_secret
    encryption_key          = var.api_keys.encryption_key
  })
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# Third-party Integration Credentials
resource "aws_secretsmanager_secret" "integrations" {
  for_each = var.integration_secrets
  
  name        = "${local.name_prefix}/integration/${each.key}"
  description = "Integration credentials for ${each.key}"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = merge(local.common_tags, {
    Integration = each.key
  })
}

resource "aws_secretsmanager_secret_version" "integrations" {
  for_each = var.integration_secrets
  
  secret_id     = aws_secretsmanager_secret.integrations[each.key].id
  secret_string = jsonencode(each.value)
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

################################################################################
# Tenant-Specific Secrets (Multi-Tenant Isolation)
################################################################################

resource "aws_secretsmanager_secret" "tenant" {
  for_each = var.tenant_secrets
  
  name        = "${local.name_prefix}/tenant/${each.key}"
  description = "Tenant-specific secrets for ${each.key}"
  kms_key_id  = aws_kms_key.secrets.arn
  
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  
  tags = merge(local.common_tags, {
    Tenant = each.key
  })
}

# IAM Policy for tenant-specific secret access
resource "aws_iam_policy" "tenant_secrets_access" {
  for_each = var.tenant_secrets
  
  name        = "${local.name_prefix}-secrets-tenant-${each.key}"
  description = "Allow access to tenant ${each.key} secrets only"
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [
          aws_secretsmanager_secret.tenant[each.key].arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = [
          aws_kms_key.secrets.arn
        ]
      }
    ]
  })
  
  tags = local.common_tags
}

################################################################################
# Secret Rotation Lambda
################################################################################

resource "aws_lambda_function" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  function_name = "${local.name_prefix}-secret-rotation"
  role          = aws_iam_role.secret_rotation[0].arn
  handler       = "index.handler"
  runtime       = "python3.11"
  timeout       = 60
  memory_size   = 256
  
  filename         = data.archive_file.secret_rotation[0].output_path
  source_code_hash = data.archive_file.secret_rotation[0].output_base64sha256
  
  environment {
    variables = {
      SECRETS_PREFIX = local.name_prefix
      KMS_KEY_ID     = aws_kms_key.secrets.id
    }
  }
  
  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.secret_rotation[0].id]
  }
  
  tags = local.common_tags
}

data "archive_file" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  type        = "zip"
  output_path = "${path.module}/lambda/secret_rotation.zip"
  
  source {
    content  = file("${path.module}/lambda/secret_rotation.py")
    filename = "index.py"
  }
}

resource "aws_lambda_permission" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  statement_id  = "AllowSecretsManagerInvocation"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.secret_rotation[0].function_name
  principal     = "secretsmanager.amazonaws.com"
}

resource "aws_iam_role" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  name = "${local.name_prefix}-secret-rotation"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  name = "secret-rotation-policy"
  role = aws_iam_role.secret_rotation[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:DescribeSecret",
          "secretsmanager:GetSecretValue",
          "secretsmanager:PutSecretValue",
          "secretsmanager:UpdateSecretVersionStage"
        ]
        Resource = "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:${local.name_prefix}/*"
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:Encrypt",
          "kms:GenerateDataKey"
        ]
        Resource = aws_kms_key.secrets.arn
      },
      {
        Effect = "Allow"
        Action = [
          "ec2:CreateNetworkInterface",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DeleteNetworkInterface"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

resource "aws_security_group" "secret_rotation" {
  count = var.enable_secret_rotation ? 1 : 0
  
  name        = "${local.name_prefix}-secret-rotation"
  description = "Security group for secret rotation Lambda"
  vpc_id      = var.vpc_id
  
  egress {
    description = "HTTPS to Secrets Manager"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  egress {
    description = "PostgreSQL for rotation"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-secret-rotation"
  })
}

################################################################################
# HashiCorp Vault on Kubernetes (Optional)
################################################################################

resource "helm_release" "vault" {
  count = var.deploy_vault ? 1 : 0
  
  name       = "vault"
  repository = "https://helm.releases.hashicorp.com"
  chart      = "vault"
  version    = var.vault_helm_version
  namespace  = kubernetes_namespace.vault[0].metadata[0].name
  
  values = [
    yamlencode({
      global = {
        enabled = true
        tlsDisable = false
      }
      
      injector = {
        enabled = true
        replicas = var.environment == "production" ? 2 : 1
        resources = {
          requests = {
            memory = "256Mi"
            cpu    = "250m"
          }
          limits = {
            memory = "512Mi"
            cpu    = "500m"
          }
        }
      }
      
      server = {
        image = {
          repository = "hashicorp/vault"
          tag        = var.vault_version
        }
        
        updateStrategyType = "RollingUpdate"
        
        resources = {
          requests = {
            memory = "512Mi"
            cpu    = "500m"
          }
          limits = {
            memory = "1Gi"
            cpu    = "1000m"
          }
        }
        
        readinessProbe = {
          enabled = true
          path    = "/v1/sys/health?standbyok=true&sealedcode=204&uninitcode=204"
        }
        
        livenessProbe = {
          enabled     = true
          path        = "/v1/sys/health?standbyok=true"
          initialDelaySeconds = 60
        }
        
        auditStorage = {
          enabled = true
          size    = "10Gi"
          storageClass = var.storage_class
        }
        
        dataStorage = {
          enabled = true
          size    = "50Gi"
          storageClass = var.storage_class
        }
        
        ha = {
          enabled  = var.environment == "production"
          replicas = var.environment == "production" ? 3 : 1
          
          raft = {
            enabled   = true
            setNodeId = true
            
            config = <<-EOT
              ui = true
              
              listener "tcp" {
                tls_disable = 0
                address = "[::]:8200"
                cluster_address = "[::]:8201"
                tls_cert_file = "/vault/userconfig/vault-tls/tls.crt"
                tls_key_file = "/vault/userconfig/vault-tls/tls.key"
              }
              
              storage "raft" {
                path = "/vault/data"
                retry_join {
                  leader_api_addr = "https://vault-0.vault-internal:8200"
                  leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
                }
                retry_join {
                  leader_api_addr = "https://vault-1.vault-internal:8200"
                  leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
                }
                retry_join {
                  leader_api_addr = "https://vault-2.vault-internal:8200"
                  leader_ca_cert_file = "/vault/userconfig/vault-tls/ca.crt"
                }
              }
              
              seal "awskms" {
                region     = "${var.aws_region}"
                kms_key_id = "${aws_kms_key.vault_unseal[0].id}"
              }
              
              telemetry {
                prometheus_retention_time = "30s"
                disable_hostname = true
              }
              
              service_registration "kubernetes" {}
            EOT
          }
        }
        
        serviceAccount = {
          create = true
          annotations = {
            "eks.amazonaws.com/role-arn" = aws_iam_role.vault[0].arn
          }
        }
        
        extraEnvironmentVars = {
          VAULT_CACERT = "/vault/userconfig/vault-tls/ca.crt"
          AWS_REGION   = var.aws_region
        }
        
        volumes = [
          {
            name = "vault-tls"
            secret = {
              secretName = kubernetes_secret.vault_tls[0].metadata[0].name
            }
          }
        ]
        
        volumeMounts = [
          {
            name      = "vault-tls"
            mountPath = "/vault/userconfig/vault-tls"
            readOnly  = true
          }
        ]
      }
      
      ui = {
        enabled = true
        serviceType = "ClusterIP"
      }
      
      csi = {
        enabled = true
      }
    })
  ]
  
  depends_on = [
    kubernetes_namespace.vault,
    kubernetes_secret.vault_tls
  ]
}

# Vault Namespace
resource "kubernetes_namespace" "vault" {
  count = var.deploy_vault ? 1 : 0
  
  metadata {
    name = "vault"
    
    labels = {
      name                           = "vault"
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }
}

# Vault TLS Secret
resource "kubernetes_secret" "vault_tls" {
  count = var.deploy_vault ? 1 : 0
  
  metadata {
    name      = "vault-tls"
    namespace = kubernetes_namespace.vault[0].metadata[0].name
  }
  
  type = "kubernetes.io/tls"
  
  data = {
    "tls.crt" = var.vault_tls_cert
    "tls.key" = var.vault_tls_key
    "ca.crt"  = var.vault_tls_ca
  }
}

# KMS Key for Vault Auto-Unseal
resource "aws_kms_key" "vault_unseal" {
  count = var.deploy_vault ? 1 : 0
  
  description             = "${local.name_prefix} - Vault auto-unseal key"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow Vault"
        Effect = "Allow"
        Principal = {
          AWS = aws_iam_role.vault[0].arn
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Resource = "*"
      }
    ]
  })
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vault-unseal"
  })
}

resource "aws_kms_alias" "vault_unseal" {
  count = var.deploy_vault ? 1 : 0
  
  name          = "alias/${local.name_prefix}-vault-unseal"
  target_key_id = aws_kms_key.vault_unseal[0].key_id
}

# IAM Role for Vault
resource "aws_iam_role" "vault" {
  count = var.deploy_vault ? 1 : 0
  
  name = "${local.name_prefix}-vault"
  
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
            "${var.oidc_provider}:sub" = "system:serviceaccount:vault:vault"
          }
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "vault" {
  count = var.deploy_vault ? 1 : 0
  
  name = "vault-permissions"
  role = aws_iam_role.vault[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Resource = aws_kms_key.vault_unseal[0].arn
      },
      {
        Effect = "Allow"
        Action = [
          "iam:GetRole"
        ]
        Resource = aws_iam_role.vault[0].arn
      }
    ]
  })
}

################################################################################
# Vault Configuration (Post-Deploy)
################################################################################

# Enable AWS Auth Method
resource "vault_auth_backend" "aws" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  type = "aws"
  path = "aws"
}

resource "vault_aws_auth_backend_client" "aws" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  backend = vault_auth_backend.aws[0].path
}

# Enable Kubernetes Auth Method
resource "vault_auth_backend" "kubernetes" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  type = "kubernetes"
  path = "kubernetes"
}

resource "vault_kubernetes_auth_backend_config" "config" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  backend         = vault_auth_backend.kubernetes[0].path
  kubernetes_host = var.kubernetes_host
}

# Secret Engines
resource "vault_mount" "kv" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  path        = "secret"
  type        = "kv-v2"
  description = "KV Version 2 secret engine"
  
  options = {
    version = "2"
  }
}

resource "vault_mount" "database" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  path        = "database"
  type        = "database"
  description = "Database secret engine for dynamic credentials"
}

resource "vault_mount" "transit" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  path        = "transit"
  type        = "transit"
  description = "Transit secret engine for encryption as a service"
}

# Transit Encryption Keys
resource "vault_transit_secret_backend_key" "tenant_data" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  backend          = vault_mount.transit[0].path
  name             = "tenant-data"
  type             = "aes256-gcm96"
  deletion_allowed = false
  exportable       = false
  
  auto_rotate_period = 2592000  # 30 days in seconds
}

resource "vault_transit_secret_backend_key" "credential_data" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  backend          = vault_mount.transit[0].path
  name             = "credential-data"
  type             = "aes256-gcm96"
  deletion_allowed = false
  exportable       = false
  
  auto_rotate_period = 2592000
}

# Policies
resource "vault_policy" "app_read" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  name = "app-read"
  
  policy = <<-EOT
    # Read application secrets
    path "secret/data/app/*" {
      capabilities = ["read", "list"]
    }
    
    # Use transit encryption
    path "transit/encrypt/tenant-data" {
      capabilities = ["update"]
    }
    
    path "transit/decrypt/tenant-data" {
      capabilities = ["update"]
    }
  EOT
}

resource "vault_policy" "database_creds" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  name = "database-creds"
  
  policy = <<-EOT
    # Get database credentials
    path "database/creds/app-role" {
      capabilities = ["read"]
    }
  EOT
}

# Kubernetes Auth Roles
resource "vault_kubernetes_auth_backend_role" "app" {
  count = var.deploy_vault && var.configure_vault ? 1 : 0
  
  backend                          = vault_auth_backend.kubernetes[0].path
  role_name                        = "app"
  bound_service_account_names      = ["default", "app-service-account"]
  bound_service_account_namespaces = ["default", "kc-system", "app"]
  token_ttl                        = 3600
  token_policies                   = ["app-read", "database-creds"]
}

################################################################################
# External Secrets Operator (ESO) Integration
################################################################################

resource "helm_release" "external_secrets" {
  count = var.deploy_external_secrets ? 1 : 0
  
  name       = "external-secrets"
  repository = "https://charts.external-secrets.io"
  chart      = "external-secrets"
  version    = var.external_secrets_version
  namespace  = "external-secrets"
  
  create_namespace = true
  
  values = [
    yamlencode({
      installCRDs = true
      
      serviceAccount = {
        create = true
        annotations = {
          "eks.amazonaws.com/role-arn" = aws_iam_role.external_secrets[0].arn
        }
      }
      
      resources = {
        requests = {
          cpu    = "100m"
          memory = "128Mi"
        }
        limits = {
          cpu    = "200m"
          memory = "256Mi"
        }
      }
    })
  ]
}

# IAM Role for External Secrets Operator
resource "aws_iam_role" "external_secrets" {
  count = var.deploy_external_secrets ? 1 : 0
  
  name = "${local.name_prefix}-external-secrets"
  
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
            "${var.oidc_provider}:sub" = "system:serviceaccount:external-secrets:external-secrets"
          }
        }
      }
    ]
  })
  
  tags = local.common_tags
}

resource "aws_iam_role_policy" "external_secrets" {
  count = var.deploy_external_secrets ? 1 : 0
  
  name = "secrets-access"
  role = aws_iam_role.external_secrets[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetResourcePolicy",
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret",
          "secretsmanager:ListSecretVersionIds",
          "secretsmanager:ListSecrets"
        ]
        Resource = "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:${local.name_prefix}/*"
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = aws_kms_key.secrets.arn
      }
    ]
  })
}

# SecretStore for AWS Secrets Manager
resource "kubernetes_manifest" "aws_secret_store" {
  count = var.deploy_external_secrets ? 1 : 0
  
  manifest = {
    apiVersion = "external-secrets.io/v1beta1"
    kind       = "ClusterSecretStore"
    metadata = {
      name = "aws-secrets-manager"
    }
    spec = {
      provider = {
        aws = {
          service = "SecretsManager"
          region  = var.aws_region
          auth = {
            jwt = {
              serviceAccountRef = {
                name      = "external-secrets"
                namespace = "external-secrets"
              }
            }
          }
        }
      }
    }
  }
  
  depends_on = [helm_release.external_secrets]
}

################################################################################
# Data Sources
################################################################################

data "aws_caller_identity" "current" {}

################################################################################
# Outputs
################################################################################

output "kms_key_arn" {
  description = "KMS key ARN for secrets encryption"
  value       = aws_kms_key.secrets.arn
}

output "kms_key_id" {
  description = "KMS key ID"
  value       = aws_kms_key.secrets.id
}

output "database_master_secret_arn" {
  description = "Database master credentials secret ARN"
  value       = aws_secretsmanager_secret.database_master.arn
}

output "database_app_secret_arn" {
  description = "Database application credentials secret ARN"
  value       = aws_secretsmanager_secret.database_app.arn
}

output "kafka_secret_arn" {
  description = "Kafka credentials secret ARN"
  value       = aws_secretsmanager_secret.kafka_scram.arn
}

output "rabbitmq_secret_arn" {
  description = "RabbitMQ credentials secret ARN"
  value       = aws_secretsmanager_secret.rabbitmq.arn
}

output "api_keys_secret_arn" {
  description = "API keys secret ARN"
  value       = aws_secretsmanager_secret.api_keys.arn
}

output "integration_secret_arns" {
  description = "Integration secrets ARNs"
  value       = { for k, v in aws_secretsmanager_secret.integrations : k => v.arn }
}

output "tenant_secret_arns" {
  description = "Tenant-specific secrets ARNs"
  value       = { for k, v in aws_secretsmanager_secret.tenant : k => v.arn }
}

output "tenant_secret_policies" {
  description = "IAM policy ARNs for tenant secret access"
  value       = { for k, v in aws_iam_policy.tenant_secrets_access : k => v.arn }
}

output "vault_endpoint" {
  description = "Vault service endpoint"
  value       = var.deploy_vault ? "https://vault.vault.svc.cluster.local:8200" : null
}

output "external_secrets_role_arn" {
  description = "External Secrets Operator IAM role ARN"
  value       = try(aws_iam_role.external_secrets[0].arn, null)
}
