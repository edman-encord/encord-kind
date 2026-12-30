# encord-kind

A local [kind](https://kind.sigs.k8s.io/) cluster for testing the Encord on-prem Helm
charts (`cord-backend/replicated/`) without a cloud account for the cluster itself.

To run the app for development, use the Docker Compose stack in
`cord-backend/local-dev/` instead. This repo is for testing the charts.

## What it sets up

| Piece               | On a customer install           | Here                                             |
| ------------------- | ------------------------------- | ------------------------------------------------ |
| Kubernetes          | EKS, AKS, GKE                   | kind, one node                                   |
| Ingress             | Cloud gateway or Envoy Gateway  | Envoy Gateway, one shared Gateway on a NodePort  |
| Postgres            | RDS, Cloud SQL, Flexible Server | `manifests/infra/postgres.yaml`                  |
| ClickHouse          | ClickHouse Cloud or self-hosted | `manifests/infra/clickhouse.yaml`                |
| Redis (`redisHost`) | ElastiCache, Memorystore        | `manifests/infra/redis.yaml`                     |
| TLS                 | Managed certificates            | Self-signed wildcard for `*.encord.localtest.me` |
| File storage        | S3, GCS, Azure Blob             | `manifests/infra/fake-gcs.yaml`                  |

`*.localtest.me` resolves to `127.0.0.1`, so `https://app.encord.localtest.me` reaches
the cluster through the kind port mappings with no `/etc/hosts` changes.

## Usage

```bash
REPLICATED_LICENSE_ID=... make up                  # cluster and prerequisites
cp values/common.example.yaml values/common.yaml
cp values/dependencies.example.yaml values/dependencies.yaml
make install                                       # charts from cord-backend master
make install CHARTS=~/git/encord-team/cord-backend/<branch>/replicated
make down
```

Needs `kind`, `kubectl`, `helm` and `openssl`, and about 12 GB of memory for Docker.
`values/resources.yaml` scales the chart defaults (about 75 GB of requests) down to
about 5 GB, with one api-server, no autoscaling and ml-inference at 0 replicas.

`REPLICATED_LICENSE_ID` is the ID of a Replicated licence (a test customer's). `make up`
turns it into the pull secret `encord-app-registry`, which every app chart expects for
`images.app.encord.com`. The proxy takes the licence ID as both username and password.

Inside the cluster, `make up` rewrites `*.encord.localtest.me` in CoreDNS to the Envoy
service, so pods reach `auth.encord.localtest.me` through the Gateway as a browser does.
Without it, the name resolves to 127.0.0.1, the pod itself.

## How the stand-ins fit

- **File storage.** The charts only take `aws`, `azure` or `gcp`, and only `gcp` has a movable
  endpoint, so the app runs in `gcp` mode against fake GCS. `scripts/generate-values.sh` makes
  up a service account key whose `token_uri` is `manifests/infra/fake-oauth.yaml`, because
  Google would refuse it a token.
- **TLS inside the cluster.** `values/local-services.yaml` mounts a CA bundle (public CAs plus
  the wildcard cert) in the app pods and sets `SSL_CERT_FILE` / `REQUESTS_CA_BUNDLE`.
- **Generated credentials** live in `.state/generated.yaml`. Keep it as long as the cluster:
  data in Postgres is encrypted with its key.

## Known gaps

- **Zitadel auth setup.** `run-auth-setup.sh` in `encord-on-prem-template` writes its
  secrets through the Azure or AWS Kubernetes provider. On kind, `zitadel-creds` and
  `zitadel-frontend-client` need writing another way.
- **Architecture.** The app images are built for amd64 only, so on Apple silicon they run
  emulated. Untested.
- **Replicated SDK** is scaled to 0, it gets no licence outside a Replicated install.
- **Other GCP APIs** (IAM and so on) are not emulated, only storage.
- **Index and Active** are off, so `encord-index-active` and Kubeflow are not installed.
