# =============================================================================
# Terraform Backend Configuration
# Knowledge Catalyst - Multi-Region State Management
# =============================================================================
# This file configures the Terraform backend for remote state storage.
# State is stored in S3 with DynamoDB locking for team collaboration.
# =============================================================================

terraform {
  required_version = ">= 1.6.0"

  # Backend configuration is set via -backend-config or backend.hcl files
  # to support multiple environments and regions
  backend "s3" {
    # These values are provided via backend config files per environment
    # bucket         = "kc-terraform-state-${region}"
    # key            = "${environment}/${region}/terraform.tfstate"
    # region         = "ap-southeast-1"
    # dynamodb_table = "kc-terraform-locks"
    # encrypt        = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.31"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 5.10"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.85"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.24"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
    mongodbatlas = {
      source  = "mongodb/mongodbatlas"
      version = "~> 1.14"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 3.23"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

# =============================================================================
# Bootstrap Module for Backend Infrastructure
# Run this FIRST to create the S3 bucket and DynamoDB table
# =============================================================================

module "terraform_state_backend" {
  source = "./modules/terraform-backend"
  count  = var.bootstrap_backend ? 1 : 0

  project_name = var.project_name
  environment  = var.environment
  region_code  = var.region_code

  # State bucket configuration
  state_bucket_name = "kc-terraform-state-${var.region_code}"
  
  # Lock table configuration
  lock_table_name = "kc-terraform-locks-${var.region_code}"

  # Replication for disaster recovery (production only)
  enable_replication = var.environment == "production"
  replica_region     = var.region_code == "apac" ? "ap-northeast-1" : (
                       var.region_code == "emea" ? "eu-west-1" : "us-west-2")

  tags = var.default_tags
}
