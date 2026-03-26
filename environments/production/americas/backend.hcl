# Backend configuration for Production Americas
# Use with: terraform init -backend-config=backend.hcl

bucket         = "kc-terraform-state-production-americas"
key            = "production/americas/terraform.tfstate"
region         = "us-east-1"
encrypt        = true
dynamodb_table = "kc-terraform-locks-production-americas"
kms_key_id     = "alias/kc-terraform-key-americas"
