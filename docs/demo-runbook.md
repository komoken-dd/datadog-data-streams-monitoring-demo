# Demo Runbook

This runbook covers the local kind and Amazon EKS environments, Datadog
resources, the demo scenarios, and teardown.

## 1. Prerequisites

- Bash on macOS or Linux; on Windows, use WSL2 because the deployment scripts
  do not support native Windows shells
- Podman 6.0 or later (reference path), or Docker with BuildKit after applying
  the [compatibility substitutions](#docker-compatibility-note-not-tested)
- kind, kubectl, and Helm
- curl, jq, OpenSSL, and the GitHub CLI
- Terraform, for the Datadog resources
- JDK 21 only for running `./mvnw verify` on the host; container image builds
  run Maven in a pinned container and do not require a host JDK
- A Datadog organization with API and application keys

The local stack runs ten JVMs, Kafka, PostgreSQL, and the Datadog Agent in one
kind node. Give the Podman machine at least 12 GiB of memory; 16 GiB is the
verified configuration. With 8 GiB the machine thrashes.

```bash
podman machine stop
podman machine set --memory 16384
podman machine start
```

Use a password manager or secret manager to inject `DD_API_KEY`, `DD_APP_KEY`,
and `DD_SITE` into the `scripts/kind-deploy`, `scripts/deploy`, and
`scripts/datadog-terraform` processes. Keep resolved keys outside the
repository and shell history.

## 2. Run locally with kind

Use [release images](#release-images) to deploy without a local application
build. To modify and build the application source instead, use:

```bash
scripts/kind-up
TARGET=kind scripts/build-images
BROKERAGE_DEMO_IMAGE_SOURCE=self-built scripts/kind-deploy
scripts/smoke-test kind
```

- `scripts/kind-up` creates the `brokerage-demo` kind cluster with the Podman
  provider, installs the pinned Strimzi and Datadog Operators, and creates the
  `brokerage-demo` namespace. It is safe to rerun.
- `scripts/build-images` builds all ten services as
  `localhost/brokerage-demo/<service>:0.1.0`. Set `IMAGE_TAG` to use another
  local tag, and pass the same value to `scripts/kind-deploy`.
- `scripts/kind-deploy` loads the local images into kind, validates the
  Datadog site and API/Application Key pair, creates the Kubernetes Secrets,
  installs the Helm chart, and restarts the applications after the Datadog
  admission controller is ready so every JVM starts with the tracer injected.
- `scripts/smoke-test kind` waits for Kafka and every Deployment, submits a
  market BUY of 100 shares of `D101` from account `A00001`, and waits until
  the order is `FILLED` with buying power, trade report, and notification
  reflected for every execution.

After deployment, filter Data Streams Monitoring to `env:local`.

Each deployment, smoke-test, and demo-control script validates the expected
Kubernetes context and namespace before changing the cluster. Confirm that `kubectl config current-context` is
`kind-brokerage-demo` before using the local demo-control commands.

Self-built images are not covered by the repository's GitHub Artifact
Attestations. The person performing the build owns that trust decision.

### Release images

The deployment scripts also support verified multi-architecture GHCR release
images:

```bash
export BROKERAGE_DEMO_RELEASE="v0.4.0"
gh auth status
scripts/kind-up
BROKERAGE_DEMO_IMAGE_SOURCE=release scripts/kind-deploy
scripts/smoke-test kind
```

The [v0.4.0 release](https://github.com/komoken-dd/datadog-data-streams-monitoring-demo/releases/tag/v0.4.0)
includes all ten brokerage services and the attested image lock
`brokerage-demo-images-v0.4.0.json`. See the
[container image policy](container-images.md) for what the release path verifies.

### Build cache and reproducibility

`scripts/build-images` uses `apps/.m2` as a container-only Maven cache. It is
ignored by Git and separate from the host Maven cache. It may grow over time;
depending on the host volume mapping, its files can also have container-derived
ownership. Delete it when you want to reclaim the space and accept a cold
dependency download on the next image build.

The image build always runs a clean Maven build in the pinned Maven and JDK
container. Spring Boot layers separate stable third-party dependencies from the
application code, and the fixed Maven output timestamp keeps unchanged layer
digests reproducible. To verify both the jar and filesystem layers without
depending on an OS-specific hash command, run:

```bash
scripts/verify-container-build order-service
```

### Docker compatibility note (not tested)

Podman is the reference and tested runtime for this repository. The
`Containerfile` also uses instructions supported by Docker BuildKit, but the
included scripts call Podman directly and do not provide a runtime switch.
Docker users must make the following substitutions in a local copy of the
scripts before running them. Finch and nerdctl are outside this compatibility
note's scope.

| Location | Podman reference | Docker substitution |
|---|---|---|
| `scripts/build-images`, `scripts/kind-up`, and the self-built path in `scripts/kind-deploy` | `require_command podman` and `podman ...` | Require and invoke `docker` instead |
| `scripts/kind-up` | `KIND_EXPERIMENTAL_PROVIDER=podman` | Set the provider to `docker` |
| `scripts/kind-up` | `podman container exists NAME` | Use `docker container inspect NAME >/dev/null 2>&1` |
| `scripts/build-images` | `podman info --format '{{.Host.Arch}}'` | Use `docker info --format '{{.Architecture}}'`; normalize `x86_64`/`amd64` to `amd64` and `aarch64`/`arm64` to `arm64` |
| `scripts/build-images` | `--source-date-epoch "${CONTAINER_SOURCE_DATE_EPOCH}" --rewrite-timestamp` | Remove both Podman-specific flags; do not replace them with `SOURCE_DATE_EPOCH` alone |
| Self-built path in `scripts/kind-deploy` | `podman image exists IMAGE` | Use `docker image inspect IMAGE >/dev/null 2>&1` |
| Self-built path in `scripts/kind-deploy` | `podman save --format docker-archive --multi-image-archive --output ARCHIVE IMAGES...` | Use `docker image save --output ARCHIVE IMAGES...` |
| Self-built path in `scripts/kind-deploy` | `KIND_EXPERIMENTAL_PROVIDER=podman` | Set the provider to `docker` |

Also export the local repository prefix so Docker creates the same image names
expected by `values-kind.yaml` and `scripts/kind-deploy`:

```bash
export REPOSITORY_PREFIX="localhost/brokerage-demo"
```

Enable BuildKit (`DOCKER_BUILDKIT=1` on engines where it is not already the
default). BuildKit's `SOURCE_DATE_EPOCH` build argument does not by itself
rewrite file timestamps inside image layers. That requires the
`rewrite-timestamp=true` image-exporter option available in BuildKit 0.13 or
later. This repository does not document or test the additional buildx
export-and-load or push workflow needed for that option.

Consequently, the Docker path does not guarantee stable filesystem-layer
digests across cache-free builds. `scripts/verify-container-build` verifies the
Podman build path only and must not be translated to Docker. Docker can still
save multiple images in one archive, and kind officially supports the Docker
provider and loading a common image archive.

This compatibility note is based on the documented Docker BuildKit and kind
interfaces. It is not an executed or continuously tested Docker support path:

- [BuildKit reproducible builds](https://github.com/moby/buildkit/blob/master/docs/build-repro.md#source_date_epoch)
- [Docker image save](https://docs.docker.com/reference/cli/docker/image/save/)
- [kind provider and image loading](https://kind.sigs.k8s.io/docs/user/quick-start/#loading-an-image-into-your-cluster)

## 3. Decide whether EKS is appropriate

The EKS path uses the same Helm chart and scripts as kind, but the
online-brokerage services were verified end to end only on kind. Expect to
validate the EKS path yourself.

The AWS stack creates VPC subnets in two Availability Zones, one NAT gateway,
an EKS control plane, and one on-demand `m8g.xlarge` ARM64 worker node with EBS
volumes in one Availability Zone. EKS requires control-plane subnets in at
least two Availability Zones even though this demo deliberately places its
worker in one. The single-AZ worker design reduces cost and is not a
high-availability production topology.

The worker, Kafka broker, PostgreSQL, and application Pods depend on that one
worker Availability Zone. An outage of that zone or worker stops the data plane;
it does not fail over to the second control-plane subnet, and EBS volumes remain
bound to their original zone. This deliberate single-node design minimizes demo
cost; it does not provide worker or Kafka failover.

This is a fresh-stack topology. Do not apply it in place over an earlier
multi-AZ VPC and EKS cluster: EKS cluster subnet updates must retain every
Availability Zone selected when the cluster was created, the managed node group
must be replaced, and existing EBS volumes may be in other zones. Back up any
required data, tear down the old stack deliberately, and create a new stack.

Before deployment:

1. Review current AWS and Datadog pricing.
2. Confirm service quotas and the intended AWS account.
3. Set an external reminder for the intended deletion date.
4. Restrict the EKS public API endpoint to your current administrator CIDR.
5. Review `cdk diff`; do not deploy changes you do not understand.

Nothing is automatically destroyed. Use the teardown commands in section 10
when the environment is no longer needed.

The CDK stack manages the VPC CNI add-on with network policy enforcement
enabled. It uses standard startup mode and explicit application policies;
network rules can converge after a Pod starts, so authenticated application
endpoints remain the primary startup access boundary. A previously self-managed
`aws-node` DaemonSet is adopted with `resolveConflicts: OVERWRITE`. Before an
existing-cluster upgrade, compare its current CNI settings with the add-on
configuration and preserve any intentional customization in IaC. Validate the
network isolation smoke check after rollout; an enabled flag alone is not proof
that traffic is denied.

The stack also reconciles tags and seven-day retention on the actual EKS
control-plane and CDK provider Lambda log groups, including groups created by
earlier deployments. The custom resource verifies the resulting tags and
retention before succeeding. It preserves unrelated existing tags and retains
the groups on deletion. Its own Lambda/framework log groups are explicitly
managed, tagged, and retained for seven days. Review this retention change
before deployment because older logs become eligible for deletion. Inspect the
`ManagedServiceLogGroups` stack output during teardown and remove retained
groups explicitly when their logs are no longer needed.

## 4. Create AWS infrastructure

The EKS path additionally requires an authenticated AWS CLI plus Node.js and
npm for AWS CDK.

The CDK stack requires:

| Variable | Purpose |
|---|---|
| `BROKERAGE_DEMO_ADMIN_CIDR` | CIDR allowed to reach the public EKS API, normally one `/32` |
| `BROKERAGE_DEMO_ADMIN_ROLE_ARN` | IAM role granted EKS cluster-admin access |
| `BROKERAGE_DEMO_NODE_INSTANCE_TYPE` | Optional worker type; defaults to `m8g.xlarge`. CDK selects the matching x86_64 or ARM64 EKS AMI automatically. |
| `BROKERAGE_DEMO_AWS_REGION` | Optional AWS region; defaults to `us-west-2` |
| `BROKERAGE_DEMO_RESOURCE_TAGS` | Optional comma-separated `key=value` tags for CDK resources and newly provisioned EBS volumes. Use the same value for infrastructure creation and application deployment. |

Supply any tags required by your AWS account through
`BROKERAGE_DEMO_RESOURCE_TAGS` in the command environment. Tag keys and values
must be nonempty after trimming surrounding whitespace; spaces within values
are preserved. Dots, slashes, and colons in keys remain literal. Empty
comma-separated entries are ignored, additional `=` characters belong to the
value, and the last occurrence of a duplicate key wins. Commas within a key or
value are not supported. The `project` tag on CDK resources is reserved by the
demo. Keep account-specific tag values outside committed configuration.

Adding or changing CDK tags on an existing stack can affect EKS custom
resources and node launch templates. Review `cdk diff` for replacements and
do not deploy a replacement over a running cluster without a migration plan.

```bash
cd infra/aws-cdk
npm ci
npm run build
npx cdk diff
npx cdk deploy
cd ../..
```

CDK does not create image repositories. Private worker nodes use the single NAT
gateway to pull application images from the registry you select, and
reviewed third-party images from their official public registries.

Worker nodes require HTTPS and DNS resolution for Docker Hub, `quay.io`,
`registry.datadoghq.com`, and the application image registry (`ghcr.io` on the
release path). Datadog PrivateLink can carry supported telemetry intake
traffic, but it does not replace access to the Datadog container registry.

Use the stack output to configure kubectl:

```bash
aws eks update-kubeconfig --region <region> --name brokerage-demo
kubectl config current-context
```

## 5. Select application images

### Self-built images for EKS

When deploying application changes instead of a published release, build and
push all ten services to a registry the worker nodes can pull from, as one release unit:

```bash
export REPOSITORY_PREFIX="REGISTRY/NAMESPACE/brokerage-demo"
export IMAGE_TAG="YOUR_IMMUTABLE_TAG"
export BROKERAGE_DEMO_EKS_CONTEXT="EXPECTED_KUBE_CONTEXT"
TARGET=eks PUSH=true scripts/build-images
```

The build writes each registry-returned `tag@digest` reference to the ignored
`deploy/values/values-self-built.json` file. Set
`BROKERAGE_DEMO_IMAGE_VALUES_FILE` to choose another output path. Do not
hand-edit this file. Configure Kubernetes pull credentials separately when
using a private registry. The script detects the selected EKS worker
architecture; do not set a build platform manually.

Self-built EKS references remain digest-pinned. They are not signed by this
repository's release workflow or verifiable with its GitHub Artifact
Attestations. The person performing the build owns that trust decision.

### Release images

Select the published brokerage release and authenticate the GitHub CLI so the
deploy script can verify the release image lock's Artifact Attestation:

```bash
export BROKERAGE_DEMO_RELEASE="v0.4.0"
gh auth status
```

Publishing a release builds all ten services from the tagged source, pushes a
semantic release tag to public GHCR, and generates SBOM, BuildKit provenance,
and GitHub Artifact Attestations. The workflow also adds
`brokerage-demo-images-<release>.json` to the GitHub Release. That lock
contains one `tag@sha256` reference per service and is passed directly to
Helm.

The deploy script downloads the public lock, validates its schema and all ten
GHCR references, and verifies that it was signed by this repository's
`release-images.yml` workflow for the selected tag and source revision. No
registry login, local application build, or image copy is required. See the
[container image policy](container-images.md) for the image inventory and
trust boundaries.

## 6. Provide credentials safely

The deployment and Terraform commands expect these values in their process
environment:

- `DD_API_KEY`
- `DD_APP_KEY`
- `DD_SITE`
- `POSTGRES_PASSWORD` on EKS when the `brokerage-demo-postgresql` Secret does
  not already exist (kind generates a random local password)

Inject secret values for each command from your password manager or secret
manager. Do not place them in this repository, an `.env` file, Terraform
variables, Helm values, command examples, or shell history.

The default deployment path creates these Kubernetes Secrets:

| Namespace | Secret | Keys |
|---|---|---|
| `datadog` | `datadog-secret` | `api-key`, `app-key` |
| `brokerage-demo` | `brokerage-demo-postgresql` | `password` |
| `brokerage-demo` | `brokerage-demo-api-auth` | Operator and service tokens, plus their matching SHA-256 verifiers |
| `brokerage-demo` | `brokerage-demo-db-<service>` for each of the seven database-backed services | `runtime-password`, `migration-password` |
| `datadog` | `brokerage-demo-runner-http` | `http-token.json`, projecting the operator credential for Private HTTP Connections |

On EKS, to provision the Datadog Secret from AWS Secrets Manager or another
system, set `BROKERAGE_DEMO_CREATE_K8S_SECRETS=false`; the deployment script
then verifies that it already exists. `BROKERAGE_DEMO_DATADOG_SECRET_NAME`
selects a Secret name other than `datadog-secret`. Provision
`brokerage-demo-postgresql` separately before deployment if PostgreSQL
credentials are also managed externally. The script preserves that Secret when
it already exists; otherwise it creates it from `POSTGRES_PASSWORD`.

With `BROKERAGE_DEMO_CREATE_K8S_SECRETS=false`, provision every Secret in the
table externally, including the application API, runtime/migration database,
and runner credentials. See [security and migration](security-and-migration.md)
for the credential boundaries, and `scripts/secret-manifest.py` and
`scripts/runner-credential-secret.py` for the generated formats.

## 7. Deploy to EKS

Set non-secret deployment context values and run the deployment inside the
credential-injected process:

```bash
export BROKERAGE_DEMO_AWS_ACCOUNT_ID="EXPECTED_12_DIGIT_ACCOUNT_ID"
export BROKERAGE_DEMO_EKS_CONTEXT="EXPECTED_KUBE_CONTEXT"
export BROKERAGE_DEMO_RELEASE="v0.4.0"

BROKERAGE_DEMO_IMAGE_SOURCE=release scripts/deploy eks
scripts/smoke-test eks
```

For self-built images, use the generated values file from section 5 and run
`BROKERAGE_DEMO_IMAGE_SOURCE=self-built scripts/deploy eks` instead.

On the self-built path, the script validates the exact ten-service set and
every `tag@digest` reference in `deploy/values/values-self-built.json` and
deliberately skips GitHub Artifact Attestation verification. On the release
path, it verifies the release lock and its Attestation before mutation. On
both paths, it verifies the active Kubernetes context, the active AWS account
against `BROKERAGE_DEMO_AWS_ACCOUNT_ID`, the Datadog site, and the
API/Application Key pair. It passes the selected image values to Helm so each
application uses its exact `tag@digest` reference and `DD_VERSION` uses the
selected release-unit tag. PostgreSQL, Strimzi, and Datadog use the reviewed
official-registry references in the chart. After rollout, the script confirms
that all application images match the selected references and that every
runtime image includes a digest.

After deployment, filter Data Streams Monitoring to `env:demo`.

### Changing EBS volume tags on an existing environment

Before making any persisted Kubernetes or Helm changes, `scripts/deploy eks`
renders the StorageClass with the same values used by the application upgrade
and submits a server-side dry run. A new or unchanged StorageClass passes.
If validation or permissions fail, the script stops before installing
operators or changing Secrets. Kubernetes rejects changes to the parameters
of an existing StorageClass, including adding, changing, or removing volume
tags. The script never deletes or replaces storage resources automatically.

For an existing `gp3` StorageClass whose tags need changing, schedule a
maintenance window for storage provisioning and use this deliberate migration:

1. Confirm the expected AWS account and Kubernetes context. Verify that all
   relevant PVCs are bound, pause new volume provisioning, and take or verify
   backups of any Kafka and PostgreSQL data you need to retain.
2. Save the existing StorageClass, PVCs, and PVs outside the repository. The
   sanitized StorageClass backup below can be used to restore its configuration
   if creating the replacement fails.

   ```bash
   migration_dir="$(mktemp -d)"
   kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" get storageclass gp3 -o json \
     | jq 'del(.metadata.uid, .metadata.resourceVersion,
               .metadata.creationTimestamp, .metadata.managedFields,
               .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"])' \
     > "${migration_dir}/gp3-backup.json"
   kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" get pvc -A -o yaml \
     > "${migration_dir}/pvc-backup.yaml"
   kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" get pv -o yaml \
     > "${migration_dir}/pv-backup.yaml"
   ```

3. With the intended `BROKERAGE_DEMO_RESOURCE_TAGS` exported, render the proposed
   StorageClass locally. Set `application_image_values` to the self-built
   image values or verified release image lock selected in section 5.

   ```bash
   scripts/resource-tag-values > "${migration_dir}/resource-tags.json"
   helm template brokerage-demo deploy/helm/brokerage-demo \
     --namespace "${BROKERAGE_NAMESPACE:-brokerage-demo}" \
     --values deploy/values/values-eks.yaml \
     --values "${application_image_values}" \
     --values "${migration_dir}/resource-tags.json" \
     --show-only templates/storage-class.yaml \
     > "${migration_dir}/gp3-rendered.yaml"
   kubectl annotate --local --overwrite \
     --filename "${migration_dir}/gp3-rendered.yaml" \
     meta.helm.sh/release-name=brokerage-demo \
     "meta.helm.sh/release-namespace=${BROKERAGE_NAMESPACE:-brokerage-demo}" \
     --output yaml > "${migration_dir}/gp3-replacement.yaml"
   ```

4. Compare the backup with the replacement. Preserve the existing name,
   provisioner, binding mode, reclaim policy, encryption, volume type, and any
   additional metadata; change only the intended tag parameters. Retain the
   Helm ownership annotations and `app.kubernetes.io/managed-by: Helm` label
   so the next Helm upgrade can manage the replacement.
5. After reviewing the backup and replacement, replace **only the
   StorageClass object** with the same name. Existing bound PVCs, PVs, and EBS
   volumes remain in place. Do not delete them or uninstall the Helm release.

   ```bash
   kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" delete storageclass gp3
   kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" create \
     --filename "${migration_dir}/gp3-replacement.yaml"
   ```

   If replacement creation fails, restore the saved StorageClass with
   `kubectl --context "${BROKERAGE_DEMO_EKS_CONTEXT}" create --filename "${migration_dir}/gp3-backup.json"`
   before resuming provisioning.
6. Rerun the deployment with the same tag environment and image selection.
   Confirm that the preflight passes, existing PVCs remain bound to the same
   volumes, and application health checks pass before resuming provisioning.

StorageClass tags apply only to EBS volumes provisioned afterward. Apply the
required tags separately to existing EBS volumes with the AWS CLI, selecting
volume IDs from the PVs' `spec.csi.volumeHandle`, and verify the tags on every
actual volume. This migration does not retag existing volumes or migrate CDK
resources. See the Kubernetes [StorageClass update validation](https://github.com/kubernetes/kubernetes/blob/v1.36.0/pkg/apis/storage/validation/validation.go#L55-L63)
and [server-side dry-run option](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_apply/)
for the underlying behavior.

The local regression suite uses real Helm rendering, local kubectl manifest
processing, and mocked AWS, Datadog, and Kubernetes service calls. It requires
Python 3, jq, Helm, and kubectl; the CDK tests use the Node.js dependencies
installed in section 4. These tests make no changes to an existing cluster:

```bash
python3 -m unittest discover -s tests -v
npm --prefix infra/aws-cdk run build
npm --prefix infra/aws-cdk test
bash -n scripts/deploy scripts/resource-tag-values
```

## 8. Create Datadog resources

Run the mock-provider regression tests independently of Datadog credentials,
variable files, and deployment state:

```bash
scripts/datadog-terraform test
```

Copy the non-secret example file:

```bash
cp infra/datadog-terraform/example.tfvars \
  infra/datadog-terraform/local.auto.tfvars
```

Replace:

- `datadog_ui_base_url` with the organization UI origin
- `datadog_site` with the same value as `DD_SITE`
- `environment` with `local` for kind or `demo` for the supplied EKS values

The environment has no default. A dashboard is intentionally tied to one
environment because its Workflow connections, when enabled, target one concrete
cluster.

Choose one control mode:

- Keep `enable_workflows = false` and leave all five connection IDs as `null`.
  The dashboard, monitors, metric configuration, and APM retention filter are
  created, and all actions remain available through `scripts/demo-control`.
- Follow [Agent-based Private Action Runner setup](private-action-runner.md),
  set `enable_workflows = true`, and replace all five connection IDs with the
  resulting Private HTTP Connection UUIDs. This also creates the seven
  dashboard Workflow controls.

Then run:

```bash
scripts/datadog-terraform init
scripts/datadog-terraform validate
scripts/datadog-terraform plan
scripts/datadog-terraform apply
scripts/datadog-terraform output
```

With workflows disabled, the plan creates one dashboard with **業務監視** and
**デモ操作** tabs, four monitors, metric metadata/tag configurations and the APM
retention filter. `output` prints `dashboard_url` for both tabs.

The three `datadog_metric_tag_configuration` resources apply to their
demo-specific metric names across the Datadog organization, not only to this
dashboard. Three of them enable the p50/p95/p99 percentiles used by the
dashboard and the reflection-delay monitor; those widgets stay empty until
apply. The APM
retention filter retains all matching demo order spans, and the Agent collects
all container logs. Review the corresponding custom-metric, indexed-span, and
log-ingestion usage before leaving the demo running.

### Separate state per environment

By default the wrapper uses ignored local state in
`infra/datadog-terraform/.terraform-state/terraform.tfstate` and the variable
file `infra/datadog-terraform/local.auto.tfvars`. To keep a separate state and
dashboard per environment, for example when an organization already has
resources from another deployment, point both at environment-specific files
with absolute paths:

```bash
export BROKERAGE_DEMO_TF_STATE="${PWD}/infra/datadog-terraform/.terraform-state/kind.tfstate"
export BROKERAGE_DEMO_TFVARS="${PWD}/infra/datadog-terraform/kind.tfvars"
scripts/datadog-terraform plan
scripts/datadog-terraform apply
```

Keep the same two variables set for every later `plan`, `apply`, `output`, and
destroy command against that environment. Both example paths are ignored by
Git. The wrapper isolates backend metadata and saved plans by canonical state
path, serializes operations for each state, and binds each plan to the selected
tfvars, implicit input files, configuration, site, credential selection, and
exact plan bytes. Changed inputs or another environment's plan are rejected
before apply. Every apply attempt consumes the plan, including partial failures;
generate and review a fresh plan before retrying. Previous shared plan paths
are no longer accepted. Do not set `TF_CLI_ARGS*` or `TF_WORKSPACE` for this
wrapper. If an interrupted process leaves a `.lock` directory, confirm that
process has stopped before removing only that lock directory. When multiple
operators need the same Terraform state, configure an encrypted remote backend
with access controls and locking instead of using the local-state wrapper
unchanged.

## DSM consumer topology

All application consumers emit DSM data by default. Keep this setting for the
multi-hop demonstration in the main dashboard’s pathway investigation section. Setting
`BROKERAGE_DEMO_DSM_FULL_TOPOLOGY=false` before deployment omits
`order-state-service` and its final consumer edges. See the
[Datadog learning guide](datadog-learning-guide.md#multi-hop-pathway-and-topology).

## 9. Run the scenarios

Before presenting, check **デモ操作 → 注文上限までの残り件数**. The used and
remaining counts describe the current synthetic epoch, not the selected
period's order count. A low remaining count requires preparation before the
session; follow [Resetting a demo epoch](#resetting-a-demo-epoch). Baseline
recovery does not delete history or replenish the budget. After presenting,
run **注文フロー停止** so idle generation does not consume the remaining budget.


Use the dashboard button when workflows are enabled, or run the equivalent CLI
command. The CLI verifies the Kubernetes context, opens a temporary
port-forward to the ClusterIP control endpoint, and prints the JSON status
returned by each call. For EKS, export `BROKERAGE_DEMO_EKS_CONTEXT` first.

```bash
scripts/demo-control kind baseline
scripts/demo-control kind opening-rush
scripts/demo-control kind buying-power-delay
scripts/demo-control kind push-outage
scripts/demo-control kind redrive
scripts/demo-control kind sell-off
scripts/demo-control kind stop
```

| Action | Effect | Ends |
|---|---|---|
| `baseline` | Baseline order flow, exchange reset, buying-power and push-provider recovery | Immediately |
| `opening-rush` | 60-second pre-open at 25 orders/s, then one opening-auction burst | Returns to baseline automatically |
| `buying-power-delay` | 2,500 ms extra processing per execution in `buying-power-service` | Until `baseline` |
| `push-outage` | Push gateway returns 503; notifications move through retries to the DLT | Until `baseline` |
| `redrive` | Queues one bounded batch of notification dead letters | Repeat until `remainingCount` is zero; run after `baseline` |
| `sell-off` | 120 seconds of extra `D105` sell orders down to limit-down | Order flow returns to baseline automatically; `D105` stays at limit-down until `baseline` |
| `stop` | Stops new orders; accepted orders continue | Until `baseline` |

Expected effects appear within tens of seconds. See
[Demo scenarios and presentation steps](demo-presentation-steps.md) for what to
observe in DSM and on the dashboard in each scenario, with approximate values
from a local run.

Run `stop` after the demonstration to stop new order intake.

For the main buying-power story, `scripts/switch-trade-demo <kind|eks>
<start|status|buy> [state-file]` follows the reserved representative account through
the existing APIs. Use an absolute state path outside this repository and preserve
it across commands, including after a timeout. `start` attempts the sale and first
buy, `status` only reads, and `buy` explicitly creates the recovery purchase after a
definitive first rejection and observed sale reflection. It does not change fault
controls or reset balances. See the [presentation sequence](demo-presentation-steps.md#representative-account-commands)
for timing and the existing approximately eight-minute presentation budget.

## Resetting a demo epoch

An epoch is one consistent set of Kafka topics/consumer offsets, database
state, and processed-event/order IDs. The order admission budget bounds new
work in an epoch; reaching it requires deliberate maintenance rather than
deleting deduplication records. Stop the generator after each presentation to
avoid using that budget or generating idle telemetry unnecessarily.

Keep compact processed-event and accepted-order IDs for the entire epoch.
Kafka's seven-day retention is not an exact deletion deadline: active segments
and cleanup timing can retain older records. Age alone therefore does not prove
that an ID is safe to forget. Never truncate processed IDs, reset consumer
offsets, or restore only PostgreSQL while retained Kafka messages remain.

Start with a read-only inventory (the output contains infrastructure identifiers
and is created with owner-only permissions):

```bash
scripts/demo-epoch-plan kind --output /private/tmp/brokerage-epoch-before.json
# EKS instead requires BROKERAGE_DEMO_EKS_CONTEXT and:
# scripts/demo-epoch-plan eks --output /private/tmp/brokerage-epoch-before-eks.json
```

This command verifies the selected context, records the namespace/workload/PVC
identities and topic specifications, and reports estimated table rows and
database size. Ownership-label gaps, foreign workloads, foreign volumes, or an
unexpected topic set require review. It never authorizes or executes deletion,
scaling, or a reset; review other namespaces as well before replacing a whole
dedicated cluster.

Use this maintenance sequence only after explicitly deciding to discard the
synthetic epoch:

1. Reserve exclusive operator access. Run `baseline` to recover providers and
   reflection processing, then `stop`; prevent other clients or workflows from
   submitting orders while maintenance is in progress. Requeue DLT batches
   until `remainingCount` reaches zero and verify their delivery. Wait for
   working orders to fill/expire, all consumer-group lag to drain, pending
   outboxes and unknown submissions to clear, and open reservations and
   execution projections to reconcile. Do not blindly release unresolved
   historical holds to make these checks pass.
2. Record replica counts and identities from the plan. Stop all ten application
   deployments, leaving Kafka and PostgreSQL available for final inspection.
   Confirm the application Pods have terminated and repeat the checks. Save
   any needed database/Kafka/offset backups as one epoch, using an approved
   storage backup procedure. Record actual ownership, PVC/PV identities, and
   retention/deletion behavior before any teardown.
3. For a dedicated local kind cluster without external/shared storage, explicitly
   use the teardown commands below and recreate it with the getting-started
   procedure. Replacing the entire cluster gives both Kafka and PostgreSQL fresh
   storage and offsets. For EKS, review a whole-environment teardown/reprovision
   plan and ensure both systems use fresh volumes. Retained old EBS/PVs must
   never be attached as half of a new epoch. There is deliberately no one-command
   data deletion script for an existing EKS environment.
4. Validate migrations, credentials, network isolation, smoke tests, and the
   empty/new epoch before allowing traffic. Repoint environment-specific
   dashboards/connections if their target identity changed. Keep admission
   stopped if any reset step fails. Resume only after finishing the full new
   epoch, or restoring the complete matching old epoch; a partially reset
   database/Kafka pair must not be restarted.

Completed detailed exchange rows can be pruned independently only because a
separate accepted-order ID tombstone now remains. Other synthetic histories and
dedupe IDs are retained until whole-epoch replacement; no age-based cleanup
claims to preserve replay correctness. Monitor the admission budget and
`demo-epoch-plan` storage output, and rotate the epoch before storage pressure.

## 10. Teardown

Destroy Datadog resources first. Keep `BROKERAGE_DEMO_TF_STATE` and
`BROKERAGE_DEMO_TFVARS` set if you used them for this environment.

```bash
scripts/datadog-terraform destroy-plan
CONFIRM_DATADOG_DESTROY=brokerage-demo scripts/datadog-terraform destroy-apply
```

Delete the local kind cluster:

```bash
KIND_EXPERIMENTAL_PROVIDER=podman kind delete cluster --name brokerage-demo
```

Review and destroy AWS resources:

```bash
cd infra/aws-cdk
npx cdk diff
npx cdk destroy
```

Finally, verify in the AWS and Datadog consoles that resources, volumes, load
balancers, log retention, and billable telemetry no longer remain.
