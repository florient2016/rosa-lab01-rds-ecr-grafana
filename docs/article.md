# Consuming AWS Managed Services from ROSA HCP the Production Way: RDS PostgreSQL, ECR, EBS/S3 and Grafana with Terraform and Ansible

*ROSA Production Labs, part 1*

## Why this lab

A Kubernetes platform rarely runs alone. In production, the stateful parts of an application usually live in managed services: a relational database, object storage, a container registry, and a monitoring stack that sees both the pods and the cloud resources behind them.

This lab builds that picture on **Red Hat OpenShift Service on AWS with Hosted Control Planes (ROSA HCP)**. The cluster is a prerequisite. Everything around it is code: Terraform for AWS, Ansible for OpenShift, Bash to glue the steps together. At the end, one command removes everything, and a second command proves that nothing is left.

The design goals are the ones you would apply in a real project:

1. **No long-lived secret anywhere.** No access keys, no database password in Git, in Terraform state or in a Kubernetes Secret written by hand.
2. **Remote, locked, encrypted state** for every Terraform stack.
3. **Every resource is tagged** so that cost, ownership and cleanup can be traced.
4. **Private by default.** No public database, no public bastion, no SSH key.
5. **Reproducible teardown.** Destroying is part of the lab, not an afterthought.

## Architecture

```mermaid
flowchart LR
  subgraph AWS["AWS account (region of the cluster)"]
    S3S[(S3 tfstate bucket<br/>versioned, native locking)]
    subgraph VPC["ROSA cluster VPC"]
      subgraph PRIV["Cluster private subnets"]
        subgraph ROSA["ROSA HCP workers"]
          APP["notes-api pod<br/>SA + STS role"]
          GRAF["Grafana (operator)<br/>SA + STS role"]
          PVC[("PVC gp3<br/>EBS, tagged")]
        end
        BAS["EC2 bastion t3.micro<br/>SSM only, no public IP"]
      end
      subgraph DB["Dedicated DB subnets (2 AZ, local route only)"]
        RDS[("RDS PostgreSQL 16<br/>encrypted, force_ssl")]
      end
    end
    ECR[(ECR notes-api<br/>immutable, scan on push)]
    S3A[(S3 app bucket)]
    SM[[Secrets Manager<br/>RDS managed secret]]
    CW[[CloudWatch]]
  end
  ECR -- pull via worker role --> APP
  APP -- 5432 TLS --> RDS
  APP -- GetSecretValue --> SM
  APP -- Put/Get --> S3A
  APP --- PVC
  BAS -- psql --> RDS
  GRAF -- Thanos querier --> APP
  GRAF -- GetMetricData --> CW
  RDS -. metrics .-> CW
```


The application, `notes-api`, is intentionally small: a Flask service that stores a note in three places at once.

- a row in **Amazon RDS for PostgreSQL**,
- a JSON object in **Amazon S3**,
- a line in an audit log on an **EBS gp3 volume** mounted through a PVC.

Its image is built locally and pushed to **Amazon ECR**. It exposes Prometheus metrics, which OpenShift user workload monitoring scrapes. A **Grafana** instance, installed with the Grafana Operator, shows those metrics next to the **CloudWatch** metrics of the RDS instance.

A minimal **EC2 bastion** (t3.micro, no public IP, no key pair, no inbound rule) gives a DBA path to PostgreSQL through AWS Systems Manager Session Manager.

The code is split by lifecycle and ownership:

| Stack | Purpose | Tag `Stack` |
|---|---|---|
| `00-bootstrap` | S3 bucket for Terraform state | `lab01-infra` |
| `10-infra` | Network for the data tier, RDS, app bucket, bastion | `lab01-infra` |
| `20-cd` | ECR, IAM roles for pods, ECR pull permission | `lab01-cd` |
| Ansible | OpenShift objects, EBS volumes, Grafana | `lab01-cd` |

The `-infra` / `-cd` split mirrors how teams usually work: the platform team owns the data tier, the delivery pipeline owns the registry and the identities of the workloads it deploys.

## Step 0: State that survives your laptop

Terraform state contains resource IDs, ARNs and sometimes sensitive values. It belongs in a versioned, encrypted, private bucket.

The bootstrap stack creates `lab01-tfstate-<account>-<region>` with:

- versioning, so a bad apply can be rolled back from a previous state version,
- SSE-KMS encryption and a bucket policy denying any non-TLS request,
- public access blocked and ACLs disabled,
- a lifecycle rule expiring old state versions after 30 days.

There is no DynamoDB table. Since Terraform 1.10, the S3 backend can lock with a lock file stored next to the state:

```bash
terraform init \
  -backend-config="bucket=${STATE_BUCKET}" \
  -backend-config="key=lab01/10-infra/terraform.tfstate" \
  -backend-config="region=${AWS_REGION}" \
  -backend-config="encrypt=true" \
  -backend-config="use_lockfile=true"
```

The bootstrap stack itself uses a local state. That is the classic chicken-and-egg case, and it is acceptable because the stack has a single bucket and is destroyed last.

## Step 1: Discover the cluster instead of hard-coding it

Rather than asking for VPC IDs and subnets, `scripts/20-infra.sh` reads the cluster:

```bash
rosa describe cluster -c "$CLUSTER_NAME" -o json > .generated/cluster.json
jq -r '.aws.subnet_ids[]' .generated/cluster.json
jq -r '.aws.sts.oidc_endpoint_url' .generated/cluster.json
jq -r '.aws.sts.instance_iam_roles.worker_role_arn' .generated/cluster.json
```

A public ROSA cluster has public and private subnets. The script keeps only the subnets whose route table has no Internet Gateway route, falling back to the VPC main route table when a subnet has no explicit association. These are the worker subnets, and they are written to a generated `tfvars.json` file that Terraform consumes.

## Step 2: A data tier you cannot expose by mistake

### Dedicated database subnets

RDS needs a subnet group spanning two Availability Zones. A single-AZ ROSA cluster only has one private subnet, so the lab creates **two dedicated subnets** for the data tier, with their own route table containing only the VPC local route. Even a wrong `publicly_accessible` flag could not make the database reachable from the Internet.

### Security group

On OpenShift with OVN-Kubernetes, traffic from a pod to a destination outside the cluster leaves with the node IP. The RDS security group therefore allows port 5432 from the **worker subnet CIDRs** and from the **bastion security group**, nothing else.

### The instance

```hcl
resource "aws_db_instance" "postgres" {
  engine                      = "postgres"
  engine_version              = "16"
  instance_class              = "db.t4g.micro"
  manage_master_user_password = true
  storage_type                = "gp3"
  storage_encrypted           = true
  publicly_accessible         = false
  parameter_group_name        = aws_db_parameter_group.this.name # rds.force_ssl = 1
  enabled_cloudwatch_logs_exports = ["postgresql"]
  ...
}
```

`manage_master_user_password = true` is the key line. RDS generates the password, stores it in **AWS Secrets Manager** and can rotate it. Terraform never sees it, so it is not in the state file either.

The CloudWatch log group that RDS would create on its own is declared in Terraform with a 7-day retention. That gives it a lifecycle, and `terraform destroy` removes it instead of leaving an orphan behind.

## Step 3: Workload identity with STS, no access keys

ROSA HCP clusters are STS clusters: they have an OIDC issuer registered as an IAM identity provider. OpenShift ships a pod identity webhook that turns a service account annotation into short-lived AWS credentials:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: notes-api
  namespace: lab01-app
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<account>:role/lab01-cd-notes-api
```

The webhook mounts a projected token and sets `AWS_ROLE_ARN` and `AWS_WEB_IDENTITY_TOKEN_FILE`. Every AWS SDK picks them up through its default credential chain. The IAM role trusts only that exact service account:

```hcl
condition {
  test     = "StringEquals"
  variable = "${local.oidc_host}:sub"
  values   = ["system:serviceaccount:lab01-app:notes-api"]
}
```

The application role can read **one** secret (the RDS master secret) and read/write objects in **one** bucket. Grafana gets its own role with CloudWatch read permissions, bound to the `grafana-sa` service account created by the operator.

At startup the application reads the database credentials from Secrets Manager and caches them for five minutes, so a rotation is picked up without a restart:

```python
@lru_cache(maxsize=1)
def _secret(_ttl_bucket: int) -> dict:
    sm = boto3.client("secretsmanager", region_name=AWS_REGION)
    return json.loads(sm.get_secret_value(SecretId=DB_SECRET_ARN)["SecretString"])

creds = _secret(int(time.time() // 300))
```

## Step 4: Pulling from ECR without a pull secret

The ECR repository is created with **immutable tags**, **scan on push** and a lifecycle policy (expire untagged images after 7 days, keep the last 20).

OpenShift on AWS configures the kubelet with the ECR credential provider, which uses the node instance role. Attaching the AWS managed policy `AmazonEC2ContainerRegistryReadOnly` to the ROSA worker role is enough; no `imagePullSecret` to create and refresh every 12 hours.

One caveat for production: ROSA account roles are often shared by several clusters with the same prefix. Granting ECR read on the worker role grants it to all of them. In a multi-tenant account, use a dedicated account-roles prefix per cluster or restrict the policy to specific repositories.

The image is built and pushed by the CD script, which skips the build when the tag already exists (immutable tags would reject it anyway):

```bash
aws ecr get-login-password | podman login --username AWS --password-stdin "$REGISTRY"
podman build --platform linux/amd64 -t "$REPO_URL:$IMAGE_TAG" app/
podman push "$REPO_URL:$IMAGE_TAG"
```

## Step 5: Block storage that is tagged and cleaned up

The default `gp3-csi` StorageClass works, but volumes it creates only carry the cluster tags. The lab adds its own class so that every EBS volume is encrypted, tagged like the rest of the project, and deleted with its claim:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: lab01-gp3-tagged
provisioner: ebs.csi.aws.com
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
parameters:
  type: gp3
  encrypted: "true"
  tagSpecification_1: "Project=lab01"
  tagSpecification_2: "Stack=lab01-cd"
  tagSpecification_3: "Owner=tete"
```

`WaitForFirstConsumer` makes sure the volume is created in the Availability Zone of the node that runs the pod. Because an EBS volume is `ReadWriteOnce`, the deployment uses the `Recreate` strategy: the old pod releases the volume before the new one starts.

S3 covers the other storage pattern: shared, durable objects reachable from any pod in any AZ. The bucket blocks public access, enforces TLS, is versioned and encrypted.

## Step 6: Monitoring the pods and the database in one place

### Application metrics

OpenShift user workload monitoring is enabled by default on ROSA. A `ServiceMonitor` is all it takes for the platform Prometheus to scrape `/metrics`:

- `notes_api_requests_total` and `notes_api_request_seconds` for rate and latency,
- `notes_api_notes_created_total` as a business metric,
- `notes_api_dependency_up{dependency="postgres|s3|volume"}` set by the readiness probe.

### Grafana Operator

Ansible installs the community Grafana Operator (channel `v5`) through OLM, then declares everything as custom resources:

- a `Grafana` instance with an edge Route and an annotated service account (STS role for CloudWatch),
- a `GrafanaDatasource` for the **Thanos querier**, authenticated with the token of a service account bound to `cluster-monitoring-view`, injected with `valuesFrom` so the token never appears in the CR,
- a `GrafanaDatasource` for **CloudWatch** using `authType: default`, which resolves to the web identity credentials,
- a `GrafanaDashboard` with application panels (rate, p95 latency, CPU, memory, PVC usage) and RDS panels (CPU, connections, free storage, write latency).

The dashboard JSON lives in the repository; Ansible only substitutes the namespace, RDS identifier and region.

## Step 7: Verify end to end

`scripts/50-verify.sh` proves each path, rather than trusting that `apply` succeeded:

1. `/readyz` returns 200: PostgreSQL, S3 and the volume all answered.
2. `POST /notes` creates a note.
3. `GET /notes` returns it: the row is in RDS.
4. `aws s3api head-object` finds the JSON object in S3.
5. `oc exec ... grep` finds the audit line on the EBS volume.
6. `aws ec2 describe-volumes` shows the EBS tags.
7. `/metrics` exposes the counters, and the Grafana URL is printed.

## Step 8: Decommission

Destroying runs in the reverse order of creation, because the layers depend on each other:

1. **Ansible `destroy.yml`**: deletes the application namespace and waits for the PV to disappear, which proves the EBS volume is gone. Then Grafana CRs (while the operator is still running to clean up), the subscription and CSV, the monitoring namespace, cluster-scoped objects and the operator CRDs.
2. **`terraform destroy` on `20-cd`**: ECR repository with its images (`force_delete`), IAM roles, the ECR policy attachment on the worker role.
3. **`terraform destroy` on `10-infra`**: RDS without final snapshot, the RDS-managed secret goes with it, the S3 bucket with all versions (`force_destroy`), subnets, bastion.
4. Optionally (`--purge-state`): the state bucket.

Finally, `scripts/check-leftovers.sh` asks the Resource Groups Tagging API for anything still tagged `Project=lab01`, plus IAM roles with the project prefix. An empty answer is the definition of done.

## What to change before calling it production

The lab trades a few protections for a one-command teardown. In a real environment:

- enable `deletion_protection` and final snapshots on RDS, remove `force_destroy` / `force_delete`,
- run RDS Multi-AZ with a backup retention that matches your RPO,
- mount the OpenShift service CA in Grafana instead of `tlsSkipVerify`,
- scope the worker role ECR permission, or use per-cluster account roles,
- run the Terraform and Ansible steps from a pipeline with its own STS role rather than from a laptop.

## Conclusion

With a few deliberate choices (STS for every identity, RDS-managed secrets, remote locked state, tags propagated down to EBS volumes, and a scripted teardown) a ROSA HCP cluster consumes AWS managed services the same way a production platform would. The next labs in the series build on this foundation.

The full code is in this repository: Terraform in `terraform/`, Ansible in `ansible/`, the orchestration in `scripts/`.
