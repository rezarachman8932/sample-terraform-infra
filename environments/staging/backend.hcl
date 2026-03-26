# Backend configuration for Staging
# Use with: terraform init -backend-config=backend.hcl

bucket         = "kc-terraform-state-staging"
key            = "staging/terraform.tfstate"
region         = "ap-southeast-1"
encrypt        = true
dynamodb_table = "kc-terraform-locks-staging"
kms_key_id     = "alias/kc-terraform-key-staging"
