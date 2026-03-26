# =============================================================================
# Messaging Module - Kafka & RabbitMQ for Event-Driven Architecture
# =============================================================================
# Amazon MSK (Managed Kafka) with tenant-partitioned topics
# Amazon MQ (RabbitMQ) for workflow orchestration
# Supports exactly-once semantics and guaranteed delivery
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

variable "kafka_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "allowed_security_group_ids" {
  type    = list(string)
  default = []
}

# Kafka Config
variable "kafka_config" {
  type = object({
    version            = string
    broker_count       = number
    instance_type      = string
    storage_per_broker = number
    retention_hours    = number
    replication_factor = number
  })
}

# RabbitMQ Config
variable "rabbitmq_config" {
  type = object({
    version       = string
    instance_type = string
    node_count    = number
  })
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
    Module      = "messaging"
    Environment = var.environment
    Region      = var.region_code
  })
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# =============================================================================
# Amazon MSK (Managed Kafka)
# =============================================================================

# -----------------------------------------------------------------------------
# KMS Key for Kafka Encryption
# -----------------------------------------------------------------------------
resource "aws_kms_key" "kafka" {
  description             = "KMS key for MSK encryption - ${local.name_prefix}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  
  tags = local.common_tags
}

resource "aws_kms_alias" "kafka" {
  name          = "alias/${local.name_prefix}-kafka"
  target_key_id = aws_kms_key.kafka.key_id
}

# -----------------------------------------------------------------------------
# Security Group for Kafka
# -----------------------------------------------------------------------------
resource "aws_security_group" "kafka" {
  name        = "${local.name_prefix}-kafka-sg"
  description = "Security group for MSK Kafka cluster"
  vpc_id      = var.vpc_id
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-kafka-sg"
  })
}

# Kafka broker ports
resource "aws_security_group_rule" "kafka_broker_tls" {
  count = length(var.allowed_security_group_ids)
  
  type                     = "ingress"
  from_port                = 9094
  to_port                  = 9094
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.kafka.id
  description              = "Kafka TLS broker access"
}

resource "aws_security_group_rule" "kafka_broker_sasl" {
  count = length(var.allowed_security_group_ids)
  
  type                     = "ingress"
  from_port                = 9096
  to_port                  = 9096
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.kafka.id
  description              = "Kafka SASL/SCRAM broker access"
}

# ZooKeeper port (internal)
resource "aws_security_group_rule" "kafka_zookeeper" {
  type              = "ingress"
  from_port         = 2181
  to_port           = 2181
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.kafka.id
  description       = "ZooKeeper internal access"
}

# Inter-broker communication
resource "aws_security_group_rule" "kafka_inter_broker" {
  type              = "ingress"
  from_port         = 9092
  to_port           = 9098
  protocol          = "tcp"
  self              = true
  security_group_id = aws_security_group.kafka.id
  description       = "Inter-broker communication"
}

resource "aws_security_group_rule" "kafka_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.kafka.id
}

# -----------------------------------------------------------------------------
# MSK Configuration
# -----------------------------------------------------------------------------
resource "aws_msk_configuration" "main" {
  name              = "${local.name_prefix}-kafka-config"
  kafka_versions    = [var.kafka_config.version]
  
  server_properties = <<-PROPERTIES
# Replication
default.replication.factor=${var.kafka_config.replication_factor}
min.insync.replicas=2
unclean.leader.election.enable=false

# Retention
log.retention.hours=${var.kafka_config.retention_hours}
log.retention.bytes=107374182400
log.segment.bytes=1073741824

# Performance
num.partitions=6
num.io.threads=8
num.network.threads=5
num.replica.fetchers=2
socket.send.buffer.bytes=102400
socket.receive.buffer.bytes=102400
socket.request.max.bytes=104857600

# Compression
compression.type=lz4
log.message.format.version=${var.kafka_config.version}

# Transactions (for exactly-once semantics)
transaction.state.log.replication.factor=${var.kafka_config.replication_factor}
transaction.state.log.min.isr=2

# Security
auto.create.topics.enable=false
delete.topic.enable=true
PROPERTIES
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# CloudWatch Log Group for MSK
# -----------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "kafka" {
  name              = "/aws/msk/${local.name_prefix}"
  retention_in_days = 30
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# MSK Cluster
# -----------------------------------------------------------------------------
resource "aws_msk_cluster" "main" {
  cluster_name           = "${local.name_prefix}-kafka"
  kafka_version          = var.kafka_config.version
  number_of_broker_nodes = var.kafka_config.broker_count
  
  broker_node_group_info {
    instance_type   = var.kafka_config.instance_type
    client_subnets  = var.kafka_subnet_ids
    security_groups = [aws_security_group.kafka.id]
    
    storage_info {
      ebs_storage_info {
        volume_size = var.kafka_config.storage_per_broker
        provisioned_throughput {
          enabled           = true
          volume_throughput = 250
        }
      }
    }
  }
  
  configuration_info {
    arn      = aws_msk_configuration.main.arn
    revision = aws_msk_configuration.main.latest_revision
  }
  
  encryption_info {
    encryption_at_rest_kms_key_arn = aws_kms_key.kafka.arn
    
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }
  
  client_authentication {
    sasl {
      scram = true
      iam   = true
    }
    tls {
      certificate_authority_arns = []
    }
  }
  
  logging_info {
    broker_logs {
      cloudwatch_logs {
        enabled   = true
        log_group = aws_cloudwatch_log_group.kafka.name
      }
    }
  }
  
  open_monitoring {
    prometheus {
      jmx_exporter {
        enabled_in_broker = true
      }
      node_exporter {
        enabled_in_broker = true
      }
    }
  }
  
  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# MSK SCRAM Credentials
# -----------------------------------------------------------------------------
resource "random_password" "kafka_admin" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "kafka_admin" {
  name       = "AmazonMSK_${local.name_prefix}_admin"
  kms_key_id = aws_kms_key.kafka.arn
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "kafka_admin" {
  secret_id = aws_secretsmanager_secret.kafka_admin.id
  secret_string = jsonencode({
    username = "kafka-admin"
    password = random_password.kafka_admin.result
  })
}

resource "aws_msk_scram_secret_association" "main" {
  cluster_arn     = aws_msk_cluster.main.arn
  secret_arn_list = [aws_secretsmanager_secret.kafka_admin.arn]
  
  depends_on = [aws_secretsmanager_secret_version.kafka_admin]
}

# =============================================================================
# Amazon MQ (RabbitMQ)
# =============================================================================

# -----------------------------------------------------------------------------
# Security Group for RabbitMQ
# -----------------------------------------------------------------------------
resource "aws_security_group" "rabbitmq" {
  name        = "${local.name_prefix}-rabbitmq-sg"
  description = "Security group for Amazon MQ RabbitMQ"
  vpc_id      = var.vpc_id
  
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rabbitmq-sg"
  })
}

# AMQP port
resource "aws_security_group_rule" "rabbitmq_amqp" {
  count = length(var.allowed_security_group_ids)
  
  type                     = "ingress"
  from_port                = 5671
  to_port                  = 5671
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.rabbitmq.id
  description              = "RabbitMQ AMQP over TLS"
}

# Web console port
resource "aws_security_group_rule" "rabbitmq_console" {
  count = length(var.allowed_security_group_ids)
  
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.rabbitmq.id
  description              = "RabbitMQ Web Console"
}

resource "aws_security_group_rule" "rabbitmq_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.rabbitmq.id
}

# -----------------------------------------------------------------------------
# RabbitMQ Credentials
# -----------------------------------------------------------------------------
resource "random_password" "rabbitmq_admin" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "rabbitmq_admin" {
  name       = "${var.project_name}/${var.environment}/rabbitmq/admin"
  kms_key_id = aws_kms_key.kafka.arn  # Reuse Kafka KMS key
  
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "rabbitmq_admin" {
  secret_id = aws_secretsmanager_secret.rabbitmq_admin.id
  secret_string = jsonencode({
    username = "rmq-admin"
    password = random_password.rabbitmq_admin.result
  })
}

# -----------------------------------------------------------------------------
# Amazon MQ RabbitMQ Broker
# -----------------------------------------------------------------------------
resource "aws_mq_broker" "rabbitmq" {
  broker_name        = "${local.name_prefix}-rabbitmq"
  engine_type        = "RabbitMQ"
  engine_version     = var.rabbitmq_config.version
  host_instance_type = var.rabbitmq_config.instance_type
  deployment_mode    = var.rabbitmq_config.node_count > 1 ? "CLUSTER_MULTI_AZ" : "SINGLE_INSTANCE"
  
  security_groups = [aws_security_group.rabbitmq.id]
  subnet_ids      = var.rabbitmq_config.node_count > 1 ? var.private_subnet_ids : [var.private_subnet_ids[0]]
  
  publicly_accessible = false
  auto_minor_version_upgrade = true
  
  encryption_options {
    use_aws_owned_key = false
    kms_key_id        = aws_kms_key.kafka.arn
  }
  
  logs {
    general = true
  }
  
  maintenance_window_start_time {
    day_of_week = "SUNDAY"
    time_of_day = "04:00"
    time_zone   = "UTC"
  }
  
  user {
    username = "rmq-admin"
    password = random_password.rabbitmq_admin.result
  }
  
  tags = local.common_tags
}

# =============================================================================
# Kafka Topic Definitions (Kubernetes ConfigMap)
# =============================================================================
resource "local_file" "kafka_topics" {
  filename = "${path.module}/manifests/kafka-topics.yaml"
  content  = <<-YAML
---
# Kafka Topics for Multi-Tenant Event-Driven Architecture
# These topics use partition keys for tenant isolation

apiVersion: v1
kind: ConfigMap
metadata:
  name: kafka-topic-config
  namespace: messaging
data:
  topics.json: |
    {
      "topics": [
        {
          "name": "credentials.created.v1",
          "partitions": 12,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "${var.kafka_config.retention_hours * 3600000}",
            "cleanup.policy": "delete",
            "compression.type": "lz4"
          },
          "description": "Credential creation events - partition by tenant_id"
        },
        {
          "name": "credentials.verified.v1",
          "partitions": 12,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "${var.kafka_config.retention_hours * 3600000}",
            "cleanup.policy": "delete",
            "compression.type": "lz4"
          },
          "description": "Credential verification events - partition by tenant_id"
        },
        {
          "name": "credentials.revoked.v1",
          "partitions": 6,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "-1",
            "cleanup.policy": "compact",
            "compression.type": "lz4"
          },
          "description": "Credential revocation events - compacted for state"
        },
        {
          "name": "notifications.email.v1",
          "partitions": 6,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "86400000",
            "cleanup.policy": "delete"
          },
          "description": "Email notification requests"
        },
        {
          "name": "audit.events.v1",
          "partitions": 12,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "-1",
            "cleanup.policy": "delete"
          },
          "description": "Audit trail events - retain indefinitely"
        },
        {
          "name": "workflows.commands.v1",
          "partitions": 6,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "604800000",
            "cleanup.policy": "delete"
          },
          "description": "n8n workflow trigger commands"
        },
        {
          "name": "dead-letter-queue",
          "partitions": 3,
          "replication_factor": ${var.kafka_config.replication_factor},
          "config": {
            "retention.ms": "-1",
            "cleanup.policy": "delete"
          },
          "description": "Failed message dead letter queue"
        }
      ]
    }
YAML
}

# =============================================================================
# Outputs
# =============================================================================
output "kafka_cluster_arn" {
  description = "MSK Cluster ARN"
  value       = aws_msk_cluster.main.arn
}

output "kafka_bootstrap_brokers_tls" {
  description = "Kafka TLS bootstrap brokers"
  value       = aws_msk_cluster.main.bootstrap_brokers_tls
  sensitive   = true
}

output "kafka_bootstrap_brokers_sasl" {
  description = "Kafka SASL/SCRAM bootstrap brokers"
  value       = aws_msk_cluster.main.bootstrap_brokers_sasl_scram
  sensitive   = true
}

output "kafka_zookeeper_connect" {
  description = "ZooKeeper connection string"
  value       = aws_msk_cluster.main.zookeeper_connect_string
  sensitive   = true
}

output "kafka_security_group_id" {
  description = "Kafka security group ID"
  value       = aws_security_group.kafka.id
}

output "kafka_credentials_secret_arn" {
  description = "Kafka admin credentials secret ARN"
  value       = aws_secretsmanager_secret.kafka_admin.arn
}

output "kafka_kms_key_arn" {
  description = "Kafka KMS key ARN"
  value       = aws_kms_key.kafka.arn
}

output "rabbitmq_broker_id" {
  description = "RabbitMQ broker ID"
  value       = aws_mq_broker.rabbitmq.id
}

output "rabbitmq_endpoints" {
  description = "RabbitMQ broker endpoints"
  value       = aws_mq_broker.rabbitmq.instances[*].endpoints
  sensitive   = true
}

output "rabbitmq_console_url" {
  description = "RabbitMQ web console URL"
  value       = aws_mq_broker.rabbitmq.instances[0].console_url
  sensitive   = true
}

output "rabbitmq_security_group_id" {
  description = "RabbitMQ security group ID"
  value       = aws_security_group.rabbitmq.id
}

output "rabbitmq_credentials_secret_arn" {
  description = "RabbitMQ admin credentials secret ARN"
  value       = aws_secretsmanager_secret.rabbitmq_admin.arn
}
