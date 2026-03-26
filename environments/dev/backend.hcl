# Backend configuration for Development
# Use with: terraform init -backend-config=backend.hcl

bucket         = "kc-terraform-state-dev"
key            = "dev/terraform.tfstate"
region         = "ap-southeast-1"
encrypt        = true
dynamodb_table = "kc-terraform-locks-dev"
