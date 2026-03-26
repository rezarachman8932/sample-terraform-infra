#!/bin/bash
# =============================================================================
# Knowledge Catalyst - Infrastructure Deployment Script
# =============================================================================
# This script handles the complete deployment workflow for KC infrastructure
# including bootstrapping, planning, and applying Terraform configurations.
# =============================================================================

set -euo pipefail

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Default values
ENVIRONMENT="${ENVIRONMENT:-}"
REGION="${REGION:-}"
ACTION="${ACTION:-plan}"
AUTO_APPROVE="${AUTO_APPROVE:-false}"
DRY_RUN="${DRY_RUN:-false}"
SKIP_VALIDATION="${SKIP_VALIDATION:-false}"

# Valid environments and regions
VALID_ENVIRONMENTS=("dev" "staging" "production")
VALID_REGIONS=("apac" "emea" "americas")

# -----------------------------------------------------------------------------
# Helper Functions
# -----------------------------------------------------------------------------

log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" >&2
}

usage() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS]

Deploy Knowledge Catalyst infrastructure using Terraform.

Options:
    -e, --environment   Environment (dev, staging, production) [required]
    -r, --region        Region (apac, emea, americas) [required]
    -a, --action        Action to perform (plan, apply, destroy, output) [default: plan]
    --auto-approve      Auto-approve apply/destroy without confirmation
    --dry-run           Show what would be done without executing
    --skip-validation   Skip pre-deployment validation checks
    -h, --help          Show this help message

Examples:
    # Plan production APAC deployment
    $(basename "$0") -e production -r apac -a plan

    # Apply staging EMEA with auto-approve
    $(basename "$0") -e staging -r emea -a apply --auto-approve

    # Destroy dev Americas
    $(basename "$0") -e dev -r americas -a destroy

Environment Variables:
    AWS_PROFILE         AWS profile to use
    TF_VAR_*            Terraform variables
    SLACK_WEBHOOK_URL   Slack webhook for notifications
    PAGERDUTY_KEY       PagerDuty service key

EOF
    exit 0
}

validate_inputs() {
    local valid=true

    # Check environment
    if [[ -z "$ENVIRONMENT" ]]; then
        log_error "Environment is required (-e/--environment)"
        valid=false
    elif [[ ! " ${VALID_ENVIRONMENTS[*]} " =~ " ${ENVIRONMENT} " ]]; then
        log_error "Invalid environment: $ENVIRONMENT. Valid: ${VALID_ENVIRONMENTS[*]}"
        valid=false
    fi

    # Check region
    if [[ -z "$REGION" ]]; then
        log_error "Region is required (-r/--region)"
        valid=false
    elif [[ ! " ${VALID_REGIONS[*]} " =~ " ${REGION} " ]]; then
        log_error "Invalid region: $REGION. Valid: ${VALID_REGIONS[*]}"
        valid=false
    fi

    # Check action
    if [[ ! "$ACTION" =~ ^(plan|apply|destroy|output|init|validate|refresh)$ ]]; then
        log_error "Invalid action: $ACTION. Valid: plan, apply, destroy, output, init, validate, refresh"
        valid=false
    fi

    if [[ "$valid" == "false" ]]; then
        echo ""
        usage
    fi
}

check_prerequisites() {
    log_info "Checking prerequisites..."

    # Check Terraform
    if ! command -v terraform &> /dev/null; then
        log_error "Terraform is not installed. Please install Terraform >= 1.6.0"
        exit 1
    fi

    local tf_version=$(terraform version -json | jq -r '.terraform_version')
    log_info "Terraform version: $tf_version"

    # Check AWS CLI
    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI is not installed"
        exit 1
    fi

    # Check AWS credentials
    if ! aws sts get-caller-identity &> /dev/null; then
        log_error "AWS credentials not configured or expired"
        exit 1
    fi

    local aws_account=$(aws sts get-caller-identity --query Account --output text)
    local aws_user=$(aws sts get-caller-identity --query Arn --output text)
    log_info "AWS Account: $aws_account"
    log_info "AWS Identity: $aws_user"

    # Check kubectl
    if ! command -v kubectl &> /dev/null; then
        log_warning "kubectl is not installed. Some post-deployment steps may fail."
    fi

    # Check helm
    if ! command -v helm &> /dev/null; then
        log_warning "Helm is not installed. Some post-deployment steps may fail."
    fi

    log_success "Prerequisites check passed"
}

validate_terraform() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    # For production, use region-specific directory
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    if [[ ! -d "$env_dir" ]]; then
        log_error "Environment directory not found: $env_dir"
        exit 1
    fi

    cd "$env_dir"

    log_info "Validating Terraform configuration..."
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would validate Terraform in $env_dir"
        return 0
    fi

    # Format check
    if ! terraform fmt -check -recursive &> /dev/null; then
        log_warning "Terraform files are not properly formatted. Running terraform fmt..."
        terraform fmt -recursive
    fi

    # Validate
    terraform validate
    
    log_success "Terraform validation passed"
}

run_security_scan() {
    if [[ "$SKIP_VALIDATION" == "true" ]]; then
        log_warning "Skipping security scan (--skip-validation)"
        return 0
    fi

    log_info "Running security scan..."

    # Check for tfsec
    if command -v tfsec &> /dev/null; then
        if [[ "$DRY_RUN" == "true" ]]; then
            log_info "[DRY RUN] Would run tfsec"
        else
            tfsec . --soft-fail || log_warning "tfsec found issues (soft-fail enabled)"
        fi
    else
        log_warning "tfsec not installed, skipping security scan"
    fi

    # Check for checkov
    if command -v checkov &> /dev/null; then
        if [[ "$DRY_RUN" == "true" ]]; then
            log_info "[DRY RUN] Would run checkov"
        else
            checkov -d . --soft-fail --quiet || log_warning "checkov found issues (soft-fail enabled)"
        fi
    fi
}

terraform_init() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    cd "$env_dir"

    log_info "Initializing Terraform..."

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would initialize Terraform with backend config"
        return 0
    fi

    # Check if backend.hcl exists
    if [[ -f "backend.hcl" ]]; then
        terraform init -backend-config=backend.hcl -upgrade
    else
        terraform init -upgrade
    fi

    log_success "Terraform initialized"
}

terraform_plan() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    cd "$env_dir"

    log_info "Creating Terraform plan..."

    local plan_file="tfplan-${ENVIRONMENT}-${REGION}-$(date +%Y%m%d-%H%M%S)"
    local var_file=""

    # Check for tfvars file
    if [[ -f "terraform.tfvars" ]]; then
        var_file="-var-file=terraform.tfvars"
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would create plan: $plan_file"
        return 0
    fi

    terraform plan $var_file -out="$plan_file" -detailed-exitcode || {
        local exit_code=$?
        if [[ $exit_code -eq 2 ]]; then
            log_info "Plan contains changes"
        else
            log_error "Plan failed"
            exit 1
        fi
    }

    log_success "Plan saved to: $plan_file"
    echo ""
    log_info "Review the plan above. To apply:"
    log_info "  terraform apply $plan_file"
}

terraform_apply() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    cd "$env_dir"

    # Find most recent plan file
    local plan_file=$(ls -t tfplan-* 2>/dev/null | head -1)

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would apply Terraform changes"
        return 0
    fi

    # Production safety check
    if [[ "$ENVIRONMENT" == "production" && "$AUTO_APPROVE" != "true" ]]; then
        log_warning "⚠️  You are about to apply changes to PRODUCTION ⚠️"
        log_warning "Environment: $ENVIRONMENT"
        log_warning "Region: $REGION"
        echo ""
        read -p "Type 'yes' to confirm: " confirm
        if [[ "$confirm" != "yes" ]]; then
            log_error "Deployment cancelled"
            exit 1
        fi
    fi

    log_info "Applying Terraform changes..."

    if [[ -n "$plan_file" ]]; then
        log_info "Using plan file: $plan_file"
        terraform apply "$plan_file"
    else
        local approve_flag=""
        if [[ "$AUTO_APPROVE" == "true" ]]; then
            approve_flag="-auto-approve"
        fi
        terraform apply $approve_flag
    fi

    log_success "Terraform apply completed"

    # Post-apply tasks
    post_apply_tasks
}

terraform_destroy() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    cd "$env_dir"

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would destroy infrastructure"
        return 0
    fi

    # Extra safety for production
    if [[ "$ENVIRONMENT" == "production" ]]; then
        log_error "⛔ DANGER: You are attempting to destroy PRODUCTION infrastructure!"
        log_error "This action is blocked by default for safety."
        log_error "If you really need to do this, use the AWS console or modify this script."
        exit 1
    fi

    log_warning "⚠️  You are about to DESTROY infrastructure ⚠️"
    log_warning "Environment: $ENVIRONMENT"
    log_warning "Region: $REGION"
    echo ""
    read -p "Type 'destroy' to confirm: " confirm
    if [[ "$confirm" != "destroy" ]]; then
        log_error "Destroy cancelled"
        exit 1
    fi

    log_info "Destroying infrastructure..."

    local approve_flag=""
    if [[ "$AUTO_APPROVE" == "true" ]]; then
        approve_flag="-auto-approve"
    fi

    terraform destroy $approve_flag

    log_success "Infrastructure destroyed"
}

terraform_output() {
    local env_dir="$ROOT_DIR/environments/$ENVIRONMENT"
    
    if [[ "$ENVIRONMENT" == "production" ]]; then
        env_dir="$env_dir/$REGION"
    fi

    cd "$env_dir"

    log_info "Terraform outputs for $ENVIRONMENT/$REGION:"
    echo ""
    terraform output
}

post_apply_tasks() {
    log_info "Running post-apply tasks..."

    # Update kubeconfig
    if command -v aws &> /dev/null && command -v kubectl &> /dev/null; then
        local cluster_name=$(terraform output -raw eks_cluster_name 2>/dev/null || echo "")
        if [[ -n "$cluster_name" ]]; then
            log_info "Updating kubeconfig for cluster: $cluster_name"
            aws eks update-kubeconfig --name "$cluster_name" --region "$AWS_REGION" --alias "kc-${ENVIRONMENT}-${REGION}"
        fi
    fi

    # Verify cluster connectivity
    if command -v kubectl &> /dev/null; then
        log_info "Verifying cluster connectivity..."
        if kubectl cluster-info &> /dev/null; then
            log_success "Cluster is accessible"
            kubectl get nodes
        else
            log_warning "Could not connect to cluster"
        fi
    fi

    # Send notification
    send_notification "Deployment completed" "Environment: $ENVIRONMENT, Region: $REGION"
}

send_notification() {
    local title="$1"
    local message="$2"

    if [[ -n "${SLACK_WEBHOOK_URL:-}" ]]; then
        log_info "Sending Slack notification..."
        curl -s -X POST -H 'Content-type: application/json' \
            --data "{\"text\":\"*$title*\n$message\"}" \
            "$SLACK_WEBHOOK_URL" > /dev/null || true
    fi
}

# Get AWS region from region code
get_aws_region() {
    case "$REGION" in
        apac) echo "ap-southeast-1" ;;
        emea) echo "eu-central-1" ;;
        americas) echo "us-east-1" ;;
        *) echo "" ;;
    esac
}

# -----------------------------------------------------------------------------
# Parse Arguments
# -----------------------------------------------------------------------------

while [[ $# -gt 0 ]]; do
    case $1 in
        -e|--environment)
            ENVIRONMENT="$2"
            shift 2
            ;;
        -r|--region)
            REGION="$2"
            shift 2
            ;;
        -a|--action)
            ACTION="$2"
            shift 2
            ;;
        --auto-approve)
            AUTO_APPROVE=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --skip-validation)
            SKIP_VALIDATION=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            ;;
    esac
done

# -----------------------------------------------------------------------------
# Main Execution
# -----------------------------------------------------------------------------

main() {
    echo ""
    echo "=============================================="
    echo "Knowledge Catalyst Infrastructure Deployment"
    echo "=============================================="
    echo ""

    validate_inputs

    # Set AWS region
    export AWS_REGION=$(get_aws_region)
    log_info "AWS Region: $AWS_REGION"

    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No changes will be made"
    fi

    check_prerequisites

    case "$ACTION" in
        init)
            terraform_init
            ;;
        validate)
            terraform_init
            validate_terraform
            run_security_scan
            ;;
        plan)
            terraform_init
            validate_terraform
            run_security_scan
            terraform_plan
            ;;
        apply)
            terraform_init
            validate_terraform
            run_security_scan
            terraform_apply
            ;;
        destroy)
            terraform_init
            terraform_destroy
            ;;
        output)
            terraform_output
            ;;
        refresh)
            terraform_init
            terraform refresh
            ;;
        *)
            log_error "Unknown action: $ACTION"
            exit 1
            ;;
    esac

    echo ""
    log_success "Deployment script completed"
}

main
