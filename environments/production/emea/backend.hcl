# Backend configuration for Production EMEA
# Use with: terraform init -backend-config=backend.hcl

bucket         = "kc-terraform-state-production-emea"
key            = "production/emea/terraform.tfstate"
region         = "eu-west-1"
encrypt        = true
dynamodb_table = "kc-terraform-locks-production-emea"
kms_key_id     = "alias/kc-terraform-key-emea"
