# Scaling & Operations Runbook

## Knowledge Catalyst Infrastructure

**Document Version:** 1.0  
**Last Updated:** February 2026  
**Owner:** Platform Engineering Team

---

## Table of Contents

1. [Scaling Overview](#scaling-overview)
2. [Horizontal Pod Autoscaling](#horizontal-pod-autoscaling)
3. [Cluster Autoscaling](#cluster-autoscaling)
4. [Database Scaling](#database-scaling)
5. [Kafka Scaling](#kafka-scaling)
6. [Performance Tuning](#performance-tuning)
7. [Capacity Planning](#capacity-planning)

---

## Scaling Overview

### Current Capacity

| Component | Current | Max Capacity | Scaling Method |
|-----------|---------|--------------|----------------|
| EKS Nodes (Application) | 6 | 30 | Cluster Autoscaler |
| API Pods | 12 | 60 | HPA (CPU/Memory) |
| Worker Pods | 6 | 30 | HPA (Queue Length) |
| PostgreSQL | db.r6g.2xlarge | db.r6g.16xlarge | Vertical + Read Replicas |
| Kafka Brokers | 3 | 9 | Manual (partition rebalancing) |
| Redis Cluster | 3 nodes | 6 nodes | Manual (add shards) |

### Scaling Triggers

| Metric | Warning | Critical | Action |
|--------|---------|----------|--------|
| CPU Utilization | 70% | 85% | Scale up pods |
| Memory Utilization | 75% | 90% | Scale up pods |
| Request Latency (p99) | 500ms | 1000ms | Scale up + investigate |
| Kafka Consumer Lag | 10,000 | 50,000 | Scale consumers |
| DB Connections | 400/500 | 480/500 | Add read replicas |

---

## Horizontal Pod Autoscaling

### View Current HPA Status

```bash
# List all HPAs
kubectl get hpa -A

# Detailed HPA status
kubectl describe hpa api-server -n kc-system

# Watch HPA in real-time
kubectl get hpa -n kc-system -w
```

### HPA Configuration

```yaml
# Example HPA for API Server
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: api-server
  namespace: kc-system
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api-server
  minReplicas: 3
  maxReplicas: 30
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 70
  - type: Resource
    resource:
      name: memory
      target:
        type: Utilization
        averageUtilization: 75
  - type: Pods
    pods:
      metric:
        name: http_requests_per_second
      target:
        type: AverageValue
        averageValue: "1000"
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300
      policies:
      - type: Percent
        value: 10
        periodSeconds: 60
    scaleUp:
      stabilizationWindowSeconds: 0
      policies:
      - type: Percent
        value: 100
        periodSeconds: 15
      - type: Pods
        value: 4
        periodSeconds: 15
      selectPolicy: Max
```

### Manual Pod Scaling

```bash
# Scale deployment immediately
kubectl scale deployment api-server -n kc-system --replicas=20

# Scale with rollout status
kubectl scale deployment api-server -n kc-system --replicas=20 && \
kubectl rollout status deployment api-server -n kc-system

# Temporary scale up for known event
kubectl annotate deployment api-server -n kc-system \
    "kubectl.kubernetes.io/last-applied-configuration-" \
    --overwrite
kubectl patch hpa api-server -n kc-system -p '{"spec":{"minReplicas":10}}'
```

---

## Cluster Autoscaling

### View Cluster Autoscaler Status

```bash
# Check cluster autoscaler logs
kubectl logs -l app=cluster-autoscaler -n kube-system --tail=100

# View node pool status
kubectl get nodes -o wide
kubectl describe nodes | grep -A5 "Allocated resources"

# Check pending pods
kubectl get pods -A --field-selector=status.phase=Pending
```

### Scale Node Pools via Terraform

```bash
# Update node pool size
cd environments/production/apac

# Edit variables or tfvars
cat >> terraform.tfvars << EOF
node_pools = {
  application = {
    min_size     = 6
    max_size     = 50
    desired_size = 10
  }
}
EOF

# Apply changes
terraform plan -target=module.kubernetes
terraform apply -target=module.kubernetes
```

### Emergency Node Scaling

```bash
# Direct ASG scaling (bypasses Terraform - use only in emergencies)
aws autoscaling set-desired-capacity \
    --auto-scaling-group-name kc-production-apac-application \
    --desired-capacity 20

# Add spot instances for cost-effective burst
aws autoscaling create-auto-scaling-group \
    --auto-scaling-group-name kc-production-apac-spot-burst \
    --mixed-instances-policy file://spot-policy.json \
    --min-size 0 \
    --max-size 20 \
    --desired-capacity 5 \
    --vpc-zone-identifier "subnet-xxx,subnet-yyy"
```

---

## Database Scaling

### PostgreSQL Read Replicas

```bash
# Current replica status
aws rds describe-db-instances \
    --query 'DBInstances[?DBClusterIdentifier==`kc-production-apac`].[DBInstanceIdentifier,DBInstanceStatus,DBInstanceClass]' \
    --output table

# Add read replica
aws rds create-db-instance \
    --db-instance-identifier kc-production-apac-replica-3 \
    --db-cluster-identifier kc-production-apac \
    --db-instance-class db.r6g.2xlarge \
    --engine aurora-postgresql \
    --availability-zone ap-southeast-1c

# Verify replica lag
psql -h $REPLICA_ENDPOINT -U admin -d knowledge_catalyst -c "
    SELECT pid, state, client_addr, sent_lsn, replay_lsn, 
           (sent_lsn - replay_lsn) as lag_bytes
    FROM pg_stat_replication;
"
```

### PostgreSQL Vertical Scaling

```bash
# Modify instance class (requires brief downtime for non-Aurora)
aws rds modify-db-instance \
    --db-instance-identifier kc-production-apac-1 \
    --db-instance-class db.r6g.4xlarge \
    --apply-immediately

# For Aurora - modify cluster instances
aws rds modify-db-cluster \
    --db-cluster-identifier kc-production-apac \
    --serverless-v2-scaling-configuration MinCapacity=4,MaxCapacity=64
```

### Connection Pooling with PgBouncer

```yaml
# PgBouncer deployment
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pgbouncer
  namespace: kc-system
spec:
  replicas: 3
  template:
    spec:
      containers:
      - name: pgbouncer
        image: edoburu/pgbouncer:1.21.0
        env:
        - name: DATABASE_URL
          valueFrom:
            secretKeyRef:
              name: database-credentials
              key: url
        - name: POOL_MODE
          value: "transaction"
        - name: MAX_CLIENT_CONN
          value: "1000"
        - name: DEFAULT_POOL_SIZE
          value: "50"
        - name: MIN_POOL_SIZE
          value: "10"
        ports:
        - containerPort: 5432
```

---

## Kafka Scaling

### Monitor Kafka Health

```bash
# Check broker status
kafka-broker-api-versions.sh --bootstrap-server $KAFKA_BROKERS

# View partition distribution
kafka-topics.sh --bootstrap-server $KAFKA_BROKERS \
    --describe --topic credentials.created.v1

# Check consumer group lag
kafka-consumer-groups.sh --bootstrap-server $KAFKA_BROKERS \
    --describe --group credential-processors --all-members
```

### Scale Kafka Consumers

```bash
# Increase consumer replicas
kubectl scale deployment credential-consumer -n kc-system --replicas=12

# Update consumer group parallelism
kubectl patch deployment credential-consumer -n kc-system -p '
{
  "spec": {
    "template": {
      "spec": {
        "containers": [{
          "name": "consumer",
          "env": [{
            "name": "KAFKA_CONSUMER_THREADS",
            "value": "4"
          }]
        }]
      }
    }
  }
}'
```

### Add Kafka Partitions

```bash
# Increase partitions for a topic
kafka-topics.sh --bootstrap-server $KAFKA_BROKERS \
    --alter --topic credentials.created.v1 \
    --partitions 24

# Verify partition assignment
kafka-topics.sh --bootstrap-server $KAFKA_BROKERS \
    --describe --topic credentials.created.v1
```

### Scale Kafka Brokers (via Terraform)

```bash
# Update broker count
cd modules/messaging
terraform apply -var="kafka_broker_count=6"

# Rebalance partitions after adding brokers
kafka-reassign-partitions.sh --bootstrap-server $KAFKA_BROKERS \
    --reassignment-json-file reassignment.json \
    --execute
```

---

## Performance Tuning

### API Server Tuning

```yaml
# Optimized resource configuration
resources:
  requests:
    cpu: "500m"
    memory: "1Gi"
  limits:
    cpu: "2000m"
    memory: "4Gi"

# Liveness and readiness probes
livenessProbe:
  httpGet:
    path: /health/live
    port: 8080
  initialDelaySeconds: 10
  periodSeconds: 10
  failureThreshold: 3
readinessProbe:
  httpGet:
    path: /health/ready
    port: 8080
  initialDelaySeconds: 5
  periodSeconds: 5
  failureThreshold: 3

# Pod disruption budget
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: api-server-pdb
spec:
  minAvailable: 75%
  selector:
    matchLabels:
      app: api-server
```

### PostgreSQL Tuning

```sql
-- Current settings
SHOW shared_buffers;
SHOW effective_cache_size;
SHOW work_mem;
SHOW maintenance_work_mem;
SHOW max_connections;

-- Recommended production settings (via parameter group)
-- shared_buffers = 25% of RAM
-- effective_cache_size = 75% of RAM
-- work_mem = RAM / max_connections / 4
-- maintenance_work_mem = 2GB for large instances

-- Query performance analysis
SELECT 
    calls,
    total_exec_time / 1000 as total_seconds,
    mean_exec_time as avg_ms,
    query
FROM pg_stat_statements
ORDER BY total_exec_time DESC
LIMIT 20;

-- Index recommendations
SELECT
    schemaname,
    relname,
    seq_scan,
    idx_scan,
    seq_tup_read,
    idx_tup_fetch
FROM pg_stat_user_tables
WHERE seq_scan > idx_scan
ORDER BY seq_scan DESC;
```

### Kafka Tuning

```properties
# Producer optimization
batch.size=65536
linger.ms=5
compression.type=lz4
acks=1  # For non-critical topics
buffer.memory=67108864

# Consumer optimization
fetch.min.bytes=1024
fetch.max.wait.ms=500
max.poll.records=500
session.timeout.ms=30000
heartbeat.interval.ms=10000

# Broker optimization
num.io.threads=8
num.network.threads=4
num.replica.fetchers=4
socket.receive.buffer.bytes=102400
socket.send.buffer.bytes=102400
```

---

## Capacity Planning

### Monthly Capacity Review Checklist

- [ ] Review resource utilization trends (CPU, memory, storage)
- [ ] Analyze growth rate of data storage
- [ ] Review API traffic patterns and growth
- [ ] Check database query performance degradation
- [ ] Evaluate Kafka partition distribution
- [ ] Review cost trends and optimization opportunities
- [ ] Update capacity projections for next quarter

### Capacity Calculations

```python
# Example capacity planning calculations

# Current metrics
current_users = 140000
current_credentials = 5000000
current_verifications_per_day = 100000

# Growth projections (monthly)
user_growth_rate = 0.10  # 10% monthly
credential_growth_rate = 0.15
verification_growth_rate = 0.12

# 6-month projections
import math

months = 6
projected_users = current_users * math.pow(1 + user_growth_rate, months)
projected_credentials = current_credentials * math.pow(1 + credential_growth_rate, months)
projected_verifications = current_verifications_per_day * math.pow(1 + verification_growth_rate, months)

print(f"6-month projections:")
print(f"  Users: {projected_users:,.0f}")
print(f"  Credentials: {projected_credentials:,.0f}")
print(f"  Daily Verifications: {projected_verifications:,.0f}")

# Resource requirements
# API pods: 1 pod per 10,000 active users
# DB storage: 1 GB per 100,000 credentials
# Kafka partitions: 1 partition per 10,000 messages/day

pods_needed = math.ceil(projected_users / 10000)
storage_needed_gb = math.ceil(projected_credentials / 100000)
partitions_needed = math.ceil(projected_verifications / 10000)

print(f"\nResource requirements:")
print(f"  API Pods: {pods_needed}")
print(f"  DB Storage (GB): {storage_needed_gb}")
print(f"  Kafka Partitions: {partitions_needed}")
```

### Cost Optimization

```bash
# Identify underutilized resources
aws ce get-rightsizing-recommendation \
    --service EC2 \
    --lookback-period-in-days 14

# Reserved Instance recommendations
aws ce get-reservation-purchase-recommendation \
    --service "Amazon Elastic Compute Cloud - Compute" \
    --account-scope PAYER

# Savings Plans recommendations
aws ce get-savings-plans-purchase-recommendation \
    --savings-plans-type COMPUTE_SP \
    --term-in-years ONE_YEAR \
    --payment-option NO_UPFRONT
```

---

## Appendix

### Quick Reference Commands

```bash
# Scale API pods to 20
kubectl scale deployment api-server -n kc-system --replicas=20

# Check all HPA statuses
kubectl get hpa -A

# View cluster capacity
kubectl describe nodes | grep -A10 "Allocated resources"

# Add PostgreSQL read replica
aws rds create-db-instance \
    --db-instance-identifier kc-prod-replica-N \
    --db-cluster-identifier kc-production-apac \
    --db-instance-class db.r6g.2xlarge \
    --engine aurora-postgresql

# Scale Kafka consumers
kubectl scale deployment credential-consumer -n kc-system --replicas=N

# Emergency node scaling
aws autoscaling set-desired-capacity \
    --auto-scaling-group-name kc-production-apac-application \
    --desired-capacity N
```

### Monitoring Dashboards

| Dashboard | URL | Purpose |
|-----------|-----|---------|
| Kubernetes | grafana.apac.knowledgecatalyst.io/d/kubernetes | Cluster overview |
| PostgreSQL | grafana.apac.knowledgecatalyst.io/d/postgres | Database performance |
| Kafka | grafana.apac.knowledgecatalyst.io/d/kafka | Messaging metrics |
| API | grafana.apac.knowledgecatalyst.io/d/api | Request latency, throughput |
| Cost | grafana.apac.knowledgecatalyst.io/d/cost | Resource costs |

### Document History

| Version | Date | Author | Changes |
|---------|------|--------|---------|
| 1.0 | Feb 2026 | Platform Team | Initial release |
