# Disaster Recovery Runbook

## Knowledge Catalyst Infrastructure

**Document Version:** 1.0  
**Last Updated:** February 2026  
**Owner:** Platform Engineering Team

---

## Table of Contents

1. [Overview](#overview)
2. [Recovery Objectives](#recovery-objectives)
3. [Disaster Scenarios](#disaster-scenarios)
4. [Recovery Procedures](#recovery-procedures)
5. [Communication Plan](#communication-plan)
6. [Post-Recovery Validation](#post-recovery-validation)

---

## Overview

This runbook provides step-by-step procedures for recovering Knowledge Catalyst infrastructure in the event of a disaster. It covers regional failures, data corruption, and complete infrastructure loss scenarios.

### Architecture Summary

- **Primary Regions:** APAC (Singapore), EMEA (Frankfurt), Americas (Virginia)
- **DR Regions:** APAC-DR (Tokyo), EMEA-DR (Dublin), Americas-DR (Oregon)
- **Data Replication:** Multi-region with RPO < 1 hour
- **Infrastructure as Code:** Terraform state replicated across regions

---

## Recovery Objectives

| Tier | RTO (Recovery Time) | RPO (Recovery Point) | Services |
|------|---------------------|----------------------|----------|
| Critical | 15 minutes | 5 minutes | Authentication, Core API, Database |
| High | 1 hour | 15 minutes | Credential verification, Notifications |
| Medium | 4 hours | 1 hour | Analytics, Reporting, Batch jobs |
| Low | 24 hours | 24 hours | Development tools, Non-critical integrations |

---

## Disaster Scenarios

### Scenario 1: Single Availability Zone Failure

**Impact:** Partial service degradation  
**Detection:** CloudWatch alarms, health check failures  
**Automatic Recovery:** Yes (Multi-AZ deployments)

**Manual Steps (if needed):**

```bash
# 1. Verify AZ status
aws ec2 describe-availability-zones --region ap-southeast-1

# 2. Check EKS node distribution
kubectl get nodes -o wide

# 3. Scale up healthy AZs if needed
kubectl scale deployment <deployment-name> --replicas=<count>
```

### Scenario 2: Regional Failure

**Impact:** Complete service outage for affected region  
**Detection:** Global health checks, Route 53 health check failures  
**Automatic Recovery:** Global Accelerator traffic rerouting

**Manual Steps:**

```bash
# 1. Verify Global Accelerator health
aws globalaccelerator list-endpoint-groups --listener-arn <listener-arn>

# 2. Update traffic dial to redirect to healthy region
aws globalaccelerator update-endpoint-group \
    --endpoint-group-arn <affected-region-arn> \
    --traffic-dial-percentage 0

# 3. Verify DNS propagation
dig api.knowledgecatalyst.io

# 4. Scale up DR region
cd environments/production/<dr-region>
terraform apply -var="scale_factor=2"
```

### Scenario 3: Database Corruption

**Impact:** Data integrity issues  
**Detection:** Application errors, data validation failures

**Recovery Steps:**

```bash
# 1. Identify corruption point
aws rds describe-db-cluster-snapshots \
    --db-cluster-identifier kc-production-apac \
    --query 'DBClusterSnapshots[*].[DBClusterSnapshotIdentifier,SnapshotCreateTime]'

# 2. Create new cluster from snapshot
aws rds restore-db-cluster-from-snapshot \
    --db-cluster-identifier kc-production-apac-restored \
    --snapshot-identifier <snapshot-id> \
    --engine aurora-postgresql \
    --db-subnet-group-name kc-database-subnet-group

# 3. Update application configuration
kubectl set env deployment/api-server \
    DATABASE_HOST=<new-cluster-endpoint>

# 4. Validate data integrity
psql -h <endpoint> -U admin -d knowledge_catalyst -c "
    SELECT COUNT(*) FROM credentials WHERE created_at > '<corruption_time>';
"
```

### Scenario 4: Kafka Cluster Failure

**Impact:** Event processing halted  
**Detection:** Consumer lag alerts, producer timeouts

**Recovery Steps:**

```bash
# 1. Check MSK cluster status
aws kafka describe-cluster --cluster-arn <cluster-arn>

# 2. If total failure, restore from backup
aws kafka create-cluster-from-snapshot \
    --cluster-name kc-kafka-restored \
    --snapshot-arn <snapshot-arn>

# 3. Update bootstrap servers in Kubernetes
kubectl create secret generic kafka-config \
    --from-literal=KAFKA_BROKERS=<new-bootstrap-servers> \
    --dry-run=client -o yaml | kubectl apply -f -

# 4. Restart consumers to reconnect
kubectl rollout restart deployment/credential-consumer
kubectl rollout restart deployment/notification-consumer

# 5. Check consumer lag
kafka-consumer-groups.sh --bootstrap-server <servers> \
    --describe --group credential-processors
```

### Scenario 5: Complete Infrastructure Loss

**Impact:** Total platform outage  
**Detection:** Multiple monitoring failures

**Recovery Steps:**

```bash
# 1. Verify Terraform state accessibility
aws s3 ls s3://kc-terraform-state-<region>/

# 2. If state is lost, restore from replica
aws s3 sync s3://kc-terraform-state-<region>-replica/ \
    s3://kc-terraform-state-<region>/

# 3. Bootstrap infrastructure in DR region
cd environments/production/<dr-region>
terraform init -backend-config=backend.hcl
terraform plan -var-file=terraform.tfvars
terraform apply -auto-approve

# 4. Restore database from cross-region replica
aws rds promote-read-replica-db-cluster \
    --db-cluster-identifier kc-production-<dr-region>-replica

# 5. Update DNS to point to DR region
aws route53 change-resource-record-sets \
    --hosted-zone-id <zone-id> \
    --change-batch file://dns-failover.json

# 6. Verify services
kubectl get pods -A
curl -k https://api.<dr-region>.knowledgecatalyst.io/health
```

---

## Recovery Procedures

### Pre-Recovery Checklist

- [ ] Incident declared and severity assigned
- [ ] On-call engineer confirmed
- [ ] Communication channels established
- [ ] Stakeholders notified
- [ ] Root cause investigation started (parallel)

### Database Recovery

#### PostgreSQL Point-in-Time Recovery

```bash
# 1. Determine recovery target time
TARGET_TIME="2026-02-01T10:30:00Z"

# 2. Restore to point in time
aws rds restore-db-cluster-to-point-in-time \
    --source-db-cluster-identifier kc-production-apac \
    --db-cluster-identifier kc-production-apac-pitr \
    --restore-to-time $TARGET_TIME \
    --restore-type full-copy

# 3. Wait for cluster to become available
aws rds wait db-cluster-available \
    --db-cluster-identifier kc-production-apac-pitr

# 4. Create DB instance in the cluster
aws rds create-db-instance \
    --db-instance-identifier kc-production-apac-pitr-1 \
    --db-cluster-identifier kc-production-apac-pitr \
    --db-instance-class db.r6g.2xlarge \
    --engine aurora-postgresql
```

#### S3 Object Recovery

```bash
# 1. List object versions
aws s3api list-object-versions \
    --bucket kc-data-apac \
    --prefix "tenants/<tenant-id>/" \
    --max-items 100

# 2. Restore specific version
aws s3api copy-object \
    --bucket kc-data-apac \
    --copy-source "kc-data-apac/tenants/<tenant-id>/credentials.json?versionId=<version>" \
    --key "tenants/<tenant-id>/credentials.json"
```

### Kubernetes Recovery

#### Cluster Rebuild

```bash
# 1. Apply Terraform to recreate cluster
cd modules/kubernetes
terraform init
terraform apply -target=aws_eks_cluster.main

# 2. Update kubeconfig
aws eks update-kubeconfig \
    --name kc-production-apac \
    --region ap-southeast-1

# 3. Restore critical workloads
kubectl apply -f manifests/critical/
kubectl apply -f manifests/core/

# 4. Restore Helm releases
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack \
    -f values/prometheus.yaml \
    -n monitoring

# 5. Verify cluster health
kubectl get nodes
kubectl get pods -A | grep -v Running
```

#### Namespace Recovery

```bash
# 1. Export namespace resources (if backup exists)
velero restore create --from-backup <backup-name> \
    --include-namespaces kc-system

# 2. Manually recreate if no backup
kubectl create namespace kc-system
kubectl apply -f manifests/kc-system/
```

---

## Communication Plan

### Escalation Matrix

| Severity | Response Time | Notification | Escalation |
|----------|---------------|--------------|------------|
| P1 (Critical) | 5 minutes | Slack, PagerDuty, SMS | VP Engineering |
| P2 (High) | 15 minutes | Slack, PagerDuty | Engineering Manager |
| P3 (Medium) | 1 hour | Slack | Team Lead |
| P4 (Low) | 4 hours | Slack | On-call Engineer |

### Status Page Updates

```bash
# Update status page via Statuspage API
curl -X POST "https://api.statuspage.io/v1/pages/<page-id>/incidents" \
    -H "Authorization: OAuth <token>" \
    -H "Content-Type: application/json" \
    -d '{
        "incident": {
            "name": "Service Degradation in APAC Region",
            "status": "investigating",
            "impact_override": "major",
            "body": "We are investigating reports of service degradation in the APAC region.",
            "component_ids": ["<component-id>"]
        }
    }'
```

### Stakeholder Communication Templates

**Initial Notification:**
> Subject: [P1] Service Incident - Knowledge Catalyst
> 
> We are currently experiencing a service incident affecting [region/service].
> Impact: [Description of user impact]
> Status: Our team is actively investigating.
> Next Update: [Time]

**Resolution Notification:**
> Subject: [RESOLVED] Service Incident - Knowledge Catalyst
> 
> The service incident reported at [time] has been resolved.
> Root Cause: [Brief description]
> Impact Duration: [Duration]
> Affected Users: [Count/percentage]
> 
> A full post-incident review will be conducted within 48 hours.

---

## Post-Recovery Validation

### Service Health Checks

```bash
# 1. API health check
curl -s https://api.knowledgecatalyst.io/health | jq .

# 2. Database connectivity
psql -h $DB_HOST -U admin -d knowledge_catalyst -c "SELECT 1;"

# 3. Kafka connectivity
kafka-broker-api-versions.sh --bootstrap-server $KAFKA_BROKERS

# 4. Cache connectivity
redis-cli -h $REDIS_HOST ping

# 5. Credential verification test
curl -X POST https://api.knowledgecatalyst.io/v1/verify \
    -H "Authorization: Bearer $TEST_TOKEN" \
    -H "Content-Type: application/json" \
    -d '{"credential_id": "test-123"}'
```

### Data Integrity Validation

```sql
-- Check credential counts
SELECT tenant_id, COUNT(*) as credential_count
FROM credentials
WHERE created_at > NOW() - INTERVAL '24 hours'
GROUP BY tenant_id;

-- Verify no orphaned records
SELECT c.id FROM credentials c
LEFT JOIN organizations o ON c.organization_id = o.id
WHERE o.id IS NULL;

-- Check audit log completeness
SELECT DATE(created_at), COUNT(*)
FROM audit_logs
WHERE created_at > NOW() - INTERVAL '7 days'
GROUP BY DATE(created_at)
ORDER BY DATE(created_at);
```

### Performance Validation

```bash
# 1. Run load test at reduced capacity
k6 run --vus 100 --duration 5m scripts/load-test.js

# 2. Check response times
curl -w "@curl-format.txt" -o /dev/null -s \
    https://api.knowledgecatalyst.io/v1/credentials

# 3. Verify autoscaling
kubectl get hpa -A
kubectl top pods -A | sort -k3 -rn | head -20
```

### Monitoring Validation

- [ ] Prometheus scraping all targets
- [ ] Grafana dashboards loading
- [ ] AlertManager rules active
- [ ] CloudWatch logs streaming
- [ ] X-Ray traces visible

---

## Appendix

### Emergency Contacts

| Role | Name | Phone | Email |
|------|------|-------|-------|
| VP Engineering | [Name] | [Phone] | [Email] |
| Platform Lead | [Name] | [Phone] | [Email] |
| DBA | [Name] | [Phone] | [Email] |
| Security | [Name] | [Phone] | [Email] |

### External Support

| Service | Support Portal | SLA |
|---------|---------------|-----|
| AWS | https://console.aws.amazon.com/support | Enterprise |
| MongoDB Atlas | https://cloud.mongodb.com/support | Enterprise |
| PagerDuty | https://support.pagerduty.com | Business |

### Document History

| Version | Date | Author | Changes |
|---------|------|--------|---------|
| 1.0 | Feb 2026 | Platform Team | Initial release |
