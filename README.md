# Sample Infrastructure Using Terraform

Enterprise-grade, multi-tenant, multi-region Infrastructure-as-Code (IaC) using Terraform for the digital trust platform.

[![Infrastructure CI/CD](https://github.com/knowledgecatalyst/infrastructure/actions/workflows/infrastructure.yml/badge.svg)](https://github.com/knowledgecatalyst/infrastructure/actions/workflows/infrastructure.yml)
[![Terraform](https://img.shields.io/badge/Terraform-≥1.6.0-623CE4?logo=terraform)](https://www.terraform.io/)
[![AWS](https://img.shields.io/badge/AWS-Cloud-FF9900?logo=amazonaws)](https://aws.amazon.com/)
[![ISO 27001](https://img.shields.io/badge/ISO-27001:2022-blue)](https://www.iso.org/isoiec-27001-information-security.html)

## Overview

This repository contains the complete infrastructure configuration, supporting:

- **1,300+ institutional clients** across 10+ countries
- **140,000+ verified users** with credentials
- **Multi-tenant isolation** (Row-Level Security to dedicated clusters)
- **Multi-region deployment** (APAC, EMEA, Americas)
- **Compliance:** ISO 27001:2022, ISO 27701:2019, GDPR, PDPA, UU PDP

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           GLOBAL LAYER                                      │
│  ┌──────────────┐  ┌───────────────┐  ┌────────────────┐                    │
│  │  CloudFlare  │  │  AWS Shield   │  │  Route 53 DNS  │                    │
│  │     CDN      │  │   Advanced    │  │  Global GSLB   │                    │
│  └──────┬───────┘  └───────┬───────┘  └───────┬────────┘                    │
└─────────┼──────────────────┼──────────────────┼─────────────────────────────┘
          │                  │                  │
          ▼                  ▼                  ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                        AWS GLOBAL ACCELERATOR                               │
└─────────────────────────────────────────────────────────────────────────────┘
          │
          ├─────────────────┬─────────────────┐
          ▼                 ▼                 ▼
┌─────────────────┐ ┌─────────────────┐ ┌─────────────────┐
│   APAC REGION   │ │   EMEA REGION   │ │ AMERICAS REGION │
│   (Singapore)   │ │   (Frankfurt)   │ │   (Virginia)    │
│                 │ │                 │ │                 │
│ ┌─────────────┐ │ │ ┌─────────────┐ │ │ ┌─────────────┐ │
│ │     ALB     │ │ │ │     ALB     │ │ │ │     ALB     │ │
│ │   + WAF     │ │ │ │   + WAF     │ │ │ │   + WAF     │ │
│ └──────┬──────┘ │ │ └──────┬──────┘ │ │ └──────┬──────┘ │
│        │        │ │        │        │ │        │        │
│ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │
│ │     EKS     │ │ │ │     EKS     │ │ │ │     EKS     │ │
│ │  Kubernetes │ │ │ │  Kubernetes │ │ │ │  Kubernetes │ │
│ │   Cluster   │ │ │ │   Cluster   │ │ │ │   Cluster   │ │
│ └──────┬──────┘ │ │ └──────┬──────┘ │ │ └──────┬──────┘ │
│        │        │ │        │        │ │        │        │
│ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │
│ │    MSK      │ │ │ │    MSK      │ │ │ │    MSK      │ │
│ │   Kafka     │ │ │ │   Kafka     │ │ │ │   Kafka     │ │
│ └──────┬──────┘ │ │ └──────┬──────┘ │ │ └──────┬──────┘ │
│        │        │ │        │        │ │        │        │
│ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │ │ ┌──────▼──────┐ │
│ │  Aurora     │ │ │ │  Aurora     │ │ │ │  Aurora     │ │
│ │ PostgreSQL  │ │ │ │ PostgreSQL  │ │ │ │ PostgreSQL  │ │
│ │ + RLS       │ │ │ │ + RLS       │ │ │ │ + RLS       │ │
│ └─────────────┘ │ │ └─────────────┘ │ │ └─────────────┘ │
└─────────────────┘ └─────────────────┘ └─────────────────┘
```

## Directory Structure

```
kc-infrastructure/
├── modules/                    # Reusable Terraform modules
│   ├── networking/             # VPC, subnets, transit gateway
│   ├── security/               # WAF, Shield, IAM, security groups
│   ├── kubernetes/             # EKS clusters, node pools, namespaces
│   ├── database/               # PostgreSQL RDS with RLS, S3
│   ├── messaging/              # MSK Kafka, Amazon MQ RabbitMQ
│   ├── monitoring/             # Prometheus, Grafana, AlertManager
│   ├── frontend/               # ECS, ALB, CloudFront
│   ├── secrets/                # HashiCorp Vault, Secrets Manager
│   ├── feature-flags/          # Unleash feature flag system
│   └── terraform-backend/      # S3 state storage, DynamoDB locking
├── environments/               # Environment-specific configurations
│   ├── dev/                    # Development environment
│   ├── staging/                # Staging environment
│   └── production/             # Production environments
│       ├── apac/               # APAC (Singapore)
│       ├── emea/               # EMEA (Frankfurt)
│       └── americas/           # Americas (Virginia)
├── global/                     # Global resources (DNS, CDN)
├── scripts/                    # Deployment automation scripts
├── docs/                       # Documentation
│   ├── DISASTER_RECOVERY.md    # DR runbook
│   └── SCALING_RUNBOOK.md      # Scaling procedures
├── .github/workflows/          # CI/CD pipelines
├── backend.tf                  # Backend configuration
├── variables.tf                # Global variables
└── README.md                   # This file
```

## Multi-Tenant Isolation Levels

| Tier | Isolation | Use Case | SLA |
|------|-----------|----------|-----|
| **Standard** | Row-Level Security | Small organizations | 99.5% |
| **Premium** | Schema Isolation | Medium organizations | 99.9% |
| **Enterprise** | Database Isolation | Large organizations | 99.95% |
| **Regulated** | Cluster Isolation | Government, Financial | 99.99% |

## Quick Start

### Prerequisites

- Terraform >= 1.6.0
- AWS CLI configured with appropriate credentials
- kubectl and helm installed
- Access to required AWS accounts

### Bootstrap State Backend

```bash
# First-time setup: create state storage infrastructure
cd modules/terraform-backend
terraform init
terraform apply -var="region_code=apac" -var="environment=production"
```

### Deploy Infrastructure

```bash
# Using the deployment script
./scripts/deploy.sh -e production -r apac -a plan
./scripts/deploy.sh -e production -r apac -a apply

# Or manually with Terraform
cd environments/production/apac
terraform init -backend-config=backend.hcl
terraform plan -var-file=terraform.tfvars
terraform apply
```

### Connect to Kubernetes

```bash
# Update kubeconfig
aws eks update-kubeconfig \
    --name kc-production-apac \
    --region ap-southeast-1 \
    --alias kc-prod-apac

# Verify connection
kubectl get nodes
kubectl get pods -A
```

## Security Features

- **Encryption at Rest:** KMS encryption for all data stores
- **Encryption in Transit:** TLS 1.2+ for all network traffic
- **WAF Protection:** OWASP Top 10, rate limiting, bot control
- **DDoS Protection:** AWS Shield Advanced
- **Network Isolation:** VPC endpoints, security groups, network policies
- **Secret Management:** HashiCorp Vault with auto-unseal
- **Audit Logging:** CloudTrail, VPC Flow Logs, Kafka audit topics

## Compliance

| Standard | Status | Coverage |
|----------|--------|----------|
| ISO 27001:2022 | ✅ Certified | All regions |
| ISO 27701:2019 | ✅ Certified | All regions |
| GDPR | ✅ Compliant | EMEA region |
| PDPA | ✅ Compliant | APAC region |
| UU PDP | ✅ Compliant | Indonesia |

## Monitoring & Observability

- **Metrics:** Prometheus with 90-day retention
- **Dashboards:** Grafana with pre-built dashboards
- **Alerting:** AlertManager → Slack, PagerDuty
- **Logging:** CloudWatch Logs, Loki
- **Tracing:** AWS X-Ray

Access Grafana: `https://grafana.<region>.knowledgecatalyst.io`

## CI/CD Pipeline

The GitHub Actions workflow provides:

1. **Security Scanning:** tfsec, Checkov
2. **Module Validation:** Format, validate, lint
3. **Plan Generation:** Automated for all PRs
4. **Deployment:** Manual approval for production
5. **Drift Detection:** Daily scheduled checks

## Documentation

- [Disaster Recovery Runbook](docs/DISASTER_RECOVERY.md)
- [Scaling & Operations Runbook](docs/SCALING_RUNBOOK.md)
