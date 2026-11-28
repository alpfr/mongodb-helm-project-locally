# MongoDB on Kubernetes with Helm: student labs

Hands-on labs for learning Helm and Helm charts by deploying a standalone
MongoDB 8.0 instance to Kubernetes. MongoDB is the workload; Helm is the subject.

The `mongodb-helm.sh` script wraps each lifecycle step and prints the real
`helm` or `kubectl` command it runs (lines starting with `+`), so you can see
and repeat every command by hand.

> For development and test only. This is a single-instance design with no
> backups, TLS or replica set. Do not use it for production data.

## What is in this repository

| Path | Purpose |
|---|---|
| `docs/MongoDB_Helm_Lab_Guide.docx` | The lab guide: concepts, nine labs, checkpoints and review questions |
| `mongodb-helm.sh` | Lifecycle script (works with Helm 3.13+ and Helm 4) |
| `charts/mongodb/` | The MongoDB chart: StatefulSet, Services, ConfigMap, test hook |
| `environments/` | Per-environment values: `dev` (Longhorn), `test` (EBS gp3), `prod` baseline |
| `seed/seed-data.js` | Sample data: customers, products and orders |
| `argocd/` | Argo CD install values and the Application manifest for the GitOps lab |

## Prerequisites

- Bash, `kubectl`, and Helm 3.13 or later (or Helm 4)
- A Kubernetes cluster you are allowed to use, with a working StorageClass
- Permission to create workloads, Services, ConfigMaps, PVCs and Secrets in one namespace

No cloud cluster? A local single-node cluster is enough for every lab:

```bash
brew install colima
colima start --kubernetes --cpu 2 --memory 4
export CONTEXT=colima STORAGE_CLASS=local-path STORAGE_SIZE=2Gi
```

## Quick start

```bash
chmod +x mongodb-helm.sh
./mongodb-helm.sh preflight        # tools, context, StorageClasses
./mongodb-helm.sh namespace
./mongodb-helm.sh create-secret    # run on its own; prompts for credentials
./mongodb-helm.sh lint
./mongodb-helm.sh package
./mongodb-helm.sh deploy --source package
./mongodb-helm.sh validate
./mongodb-helm.sh helm-test
./mongodb-helm.sh seed             # load sample data
```

Run `./mongodb-helm.sh --help` for every action and option. Add `--dry-run` to
any changing action to see what it would do first.

## GitOps with Argo CD (Lab 10)

The same chart can be deployed by Argo CD from this repository instead of by
hand with Helm. Argo CD is installed with Helm, then one Application manifest
tells it to keep the `mongodb` namespace equal to `charts/mongodb` in Git.

```bash
./mongodb-helm.sh argocd-install   # helm repo add + helm upgrade --install argo/argo-cd
./mongodb-helm.sh argocd-ui        # UI on http://localhost:8080 (second terminal)
./mongodb-helm.sh destroy          # remove the Helm release; Secret and data are kept
./mongodb-helm.sh argocd-app       # apply argocd/application.yaml
./mongodb-helm.sh argocd-status
```

Before applying, set `persistence.storageClass` in `argocd/application.yaml`
to your cluster's class, and point `repoURL` at your own fork if you want to
push changes. The lab install of Argo CD is not hardened (plain HTTP, default
admin account); use it on a private lab cluster only.

## Settings

Set these as environment variables, or pass the matching option for one command.

| Variable | Option | Default |
|---|---|---|
| `CONTEXT` | `--context` | current kube context |
| `NAMESPACE` | `--namespace` | `mongodb` |
| `RELEASE_NAME` | `--release` | `mongodb` |
| `SECRET_NAME` | `--secret` | `mongodb-secret` |
| `ENVIRONMENT` | `--env` | `dev` |
| `STORAGE_CLASS` | `--storage-class` | from the environment file |
| `STORAGE_SIZE` | `--storage-size` | from the environment file |
| `CHART_VERSION` | `--version` | `0.1.0` |

On a shared cluster, give each student a namespace (for example
`NAMESPACE=mongodb-ab`) so releases do not collide.

## Credentials

Credentials are never stored in this repository, in the chart or in a values
file. `create-secret` prompts for them and writes a Kubernetes Secret; the
chart only refers to that Secret by name. Do not commit real credentials.

## Clean up

```bash
./mongodb-helm.sh destroy          # remove the release; keep the Secret and data
./mongodb-helm.sh destroy-all      # remove the release, the data and the Secret
```

The namespace is kept. Remove it with `kubectl delete namespace mongodb`.

## Verification status

- `helm lint --strict` and `helm template` pass for dev, test and prod (Helm 4.3.2).
- The script passes `bash -n` and `shellcheck`.
