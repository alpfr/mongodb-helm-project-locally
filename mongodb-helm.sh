#!/usr/bin/env bash
# =============================================================================
# mongodb-helm.sh - MongoDB custom Helm chart lifecycle manager (teaching edition)
#
# Works with Helm 3.13+ and Helm 4. Every action is a thin wrapper around one
# or two helm/kubectl commands, and the script prints each command (prefixed
# with "+") before running it - long commands one flag per line - so you can
# always see what Helm is being asked to do and repeat it by hand.
#
# Reading order for students:
#   1. Defaults and usage()        - what can be configured
#   2. Argument parsing            - how options override environment variables
#   3. Derived settings            - how the helm/kubectl command lines are built
#   4. Helper functions            - secret, namespace and safety checks
#   5. The ACTION case statement   - one branch per lifecycle step
# =============================================================================
set -euo pipefail   # stop on errors, unset variables and failed pipelines
umask 077           # any temporary file is readable by the current user only

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ----------------------------------------------------------------------------
# 1. Defaults. Each can be overridden by an environment variable, and most by
#    a command-line option (options win over environment variables).
# ----------------------------------------------------------------------------
RELEASE_NAME=${RELEASE_NAME:-mongodb}
NAMESPACE=${NAMESPACE:-mongodb}
SECRET_NAME=${SECRET_NAME:-mongodb-secret}
ENVIRONMENT=${ENVIRONMENT:-dev}
CHART_VERSION=${CHART_VERSION:-0.1.0}
CHART_PATH=${CHART_PATH:-$ROOT/charts/mongodb}
PACKAGE_DIR=${PACKAGE_DIR:-$ROOT/packages}
SOURCE=${SOURCE:-local}
HELM_TIMEOUT=${HELM_TIMEOUT:-10m}
CONTEXT=${CONTEXT:-}
STORAGE_CLASS=${STORAGE_CLASS:-}
STORAGE_SIZE=${STORAGE_SIZE:-}
SEED_FILE=${SEED_FILE:-$ROOT/seed/seed-data.js}
# Argo CD (Lab 10)
ARGOCD_NAMESPACE=${ARGOCD_NAMESPACE:-argocd}
ARGOCD_RELEASE=argocd           # the chart names its Services after this release
ARGOCD_CHART_VERSION=${ARGOCD_CHART_VERSION:-}   # empty = latest chart version
ARGOCD_VALUES=${ARGOCD_VALUES:-$ROOT/argocd/values-argocd.yaml}
ARGOCD_APP_FILE=${ARGOCD_APP_FILE:-$ROOT/argocd/application.yaml}
ARGOCD_APP=${ARGOCD_APP:-mongodb}
ARGOCD_PORT=${ARGOCD_PORT:-8080}
REVISION=${REVISION:-}          # empty = roll back to the previous revision
DRY_RUN=false
YES=false
QUIET=false

# Keys the chart expects inside the Kubernetes Secret.
USERNAME_KEY=mongodb-root-username
PASSWORD_KEY=mongodb-root-password

ACTIONS=' preflight create-chart namespace create-secret validate-secret lint template show package install deploy upgrade validate values manifest test helm-test seed status history logs rollback destroy destroy-secret destroy-data destroy-all argocd-install argocd-ui argocd-app argocd-status argocd-app-delete argocd-uninstall '

usage() {
  cat <<'HELP'
Usage: ./mongodb-helm.sh ACTION [options]

Prepare
  preflight        Show tool versions, kube context and StorageClasses
  create-chart     helm create (generic scaffold, for comparison only)
  namespace        Create the namespace if it does not exist
  create-secret    Prompt for root credentials and store them in a Secret
  validate-secret  Check the Secret has both keys (values are never printed)

Build
  lint             helm lint --strict with the environment values
  template         helm template (render manifests locally, nothing deployed)
  show             helm show chart + helm show values
  package          helm lint, then helm package into PACKAGE_DIR

Deploy
  install          helm install            (first installation only)
  deploy           helm upgrade --install  (install or upgrade; recommended)
  upgrade          helm upgrade            (release must already exist)

Inspect
  status history   helm status / helm history
  values manifest  helm get values --all / helm get manifest
  validate         Secret, release, rollout and resource checks
  test             Authenticate and ping from inside the MongoDB pod
  helm-test        helm test (runs the chart's test hook pod)
  logs             Last 100 log lines of the MongoDB pod
  seed             Load sample data from seed/seed-data.js (safe to repeat)

Change and remove
  rollback         helm rollback (previous revision unless --revision is set)
  destroy          helm uninstall; Secret and PVC are kept
  destroy-secret   Delete the Secret (release must be uninstalled)
  destroy-data     Delete the PVC  (release must be uninstalled; data loss)
  destroy-all      Uninstall, then delete PVC and Secret; namespace is kept

GitOps with Argo CD (Lab 10)
  argocd-install     helm repo add + helm upgrade --install argo/argo-cd
  argocd-ui          Port-forward the Argo CD UI to http://localhost:8080
  argocd-app         Apply argocd/application.yaml (Argo CD deploys MongoDB)
  argocd-status      Show the Application's sync and health status
  argocd-app-delete  Delete the Application and the resources it manages
  argocd-uninstall   helm uninstall Argo CD

Options
  --namespace NAME     --release NAME       --secret NAME
  --env dev|test|prod  --source local|package
  --version VERSION    --context CONTEXT    --timeout 10m
  --storage-class NAME --storage-size 10Gi  --revision NUMBER
  --dry-run            Show what would change without changing it
  --yes                Skip the confirmation prompt (automation only)
  --quiet              Do not print the underlying helm/kubectl commands
  --help

Environment overrides: CHART_PATH, PACKAGE_DIR, VALUES_FILE, RELEASE_NAME,
NAMESPACE, SECRET_NAME, ENVIRONMENT, CHART_VERSION, SOURCE, CONTEXT,
HELM_TIMEOUT, STORAGE_CLASS, STORAGE_SIZE, REVISION, SEED_FILE,
ARGOCD_NAMESPACE, ARGOCD_CHART_VERSION, ARGOCD_VALUES, ARGOCD_APP_FILE,
ARGOCD_APP, ARGOCD_PORT.

Place this script in the project root (next to charts/ and environments/).
Requires Bash, kubectl and Helm 3.13+ or Helm 4.
HELP
}

log()  { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
warn() { log "WARNING: $*"; }
die()  { log "ERROR: $*"; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is required but was not found in PATH"; }

# ----------------------------------------------------------------------------
# 2. Argument parsing
# ----------------------------------------------------------------------------
[[ $# -gt 0 ]] || { usage; exit 1; }
ACTION=$1; shift
[[ "$ACTION" != --help && "$ACTION" != -h ]] || { usage; exit 0; }
[[ "$ACTIONS" == *" $ACTION "* ]] || { usage; die "Unknown action: $ACTION"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift; continue ;;
    --yes)     YES=true;     shift; continue ;;
    --quiet)   QUIET=true;   shift; continue ;;
    --help|-h) usage; exit 0 ;;
    --namespace|--release|--secret|--env|--source|--version|--context|--timeout|--storage-class|--storage-size|--revision) ;;
    *) die "Unknown option $1 (see --help)" ;;
  esac
  [[ $# -ge 2 && "$2" != --* ]] || die "Missing value for $1"
  case "$1" in
    --namespace)     NAMESPACE=$2 ;;
    --release)       RELEASE_NAME=$2 ;;
    --secret)        SECRET_NAME=$2 ;;
    --env)           ENVIRONMENT=$2 ;;
    --source)        SOURCE=$2 ;;
    --version)       CHART_VERSION=$2 ;;
    --context)       CONTEXT=$2 ;;
    --timeout)       HELM_TIMEOUT=$2 ;;
    --storage-class) STORAGE_CLASS=$2 ;;
    --storage-size)  STORAGE_SIZE=$2 ;;
    --revision)      REVISION=$2 ;;
  esac
  shift 2
done

# Validate early so that a typo never reaches the cluster.
case "$ENVIRONMENT" in dev|test|prod) ;; *) die 'Environment must be dev, test or prod' ;; esac
case "$SOURCE" in local|package) ;; *) die 'Source must be local or package' ;; esac
for name in "$RELEASE_NAME" "$NAMESPACE" "$SECRET_NAME"; do
  [[ "$name" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ && ${#name} -le 63 ]] || die "Invalid Kubernetes name: $name"
done
[[ ${#RELEASE_NAME} -le 53 ]] || die 'Helm release name must be at most 53 characters'
[[ "$CHART_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][a-zA-Z0-9.+-]+)?$ ]] || die 'Chart version must be semantic, for example 0.2.0'
[[ -z "$REVISION" || "$REVISION" =~ ^[1-9][0-9]*$ ]] || die 'Revision must be a positive number (see: history)'
[[ "$HELM_TIMEOUT" =~ ^([0-9]+[smh])+$ ]] || die 'Timeout must look like 300s, 10m or 1h'
[[ -z "$STORAGE_SIZE" || "$STORAGE_SIZE" =~ ^[1-9][0-9]*(Mi|Gi|Ti)$ ]] || die 'Storage size must look like 5Gi'

# ----------------------------------------------------------------------------
# 3. Derived settings
# ----------------------------------------------------------------------------
VALUES_FILE=${VALUES_FILE:-$ROOT/environments/values-$ENVIRONMENT.yaml}
CHART_PACKAGE="$PACKAGE_DIR/mongodb-$CHART_VERSION.tgz"
CHART=$CHART_PATH                               # --source local: chart directory
[[ "$SOURCE" != package ]] || CHART=$CHART_PACKAGE   # --source package: .tgz

# Values passed to every lint/template/install/upgrade. Precedence in Helm is:
# chart values.yaml  <  -f environment file  <  --set / --set-string (wins).
V=(-f "$VALUES_FILE"
   --set-string "auth.existingSecret=$SECRET_NAME"
   --set-string "auth.usernameKey=$USERNAME_KEY"
   --set-string "auth.passwordKey=$PASSWORD_KEY"
   --set-string "fullnameOverride=$RELEASE_NAME")
[[ -z "$STORAGE_CLASS" ]] || V+=(--set-string "persistence.storageClass=$STORAGE_CLASS")
[[ -z "$STORAGE_SIZE"  ]] || V+=(--set-string "persistence.size=$STORAGE_SIZE")

# Names the chart creates. The StatefulSet is named after the release (because
# of fullnameOverride) and its volume claim template is called "mongodb-data".
POD="$RELEASE_NAME-0"
PVC="mongodb-data-$RELEASE_NAME-0"
TEST_POD="$RELEASE_NAME-test-connection"

# kubectl/helm command prefixes; filled in by cluster() once the context is known.
KC=(kubectl)   # cluster-scoped kubectl (no namespace)
K=(kubectl)    # namespaced kubectl
ROLLBACK_FLAG=--atomic
WAIT_FLAG=--wait

# ----------------------------------------------------------------------------
# 4. Helper functions
# ----------------------------------------------------------------------------

# Print a command the way you would type it.
echo_cmd() {
  $QUIET && return 0
  local prefix=$1 out arg quoted
  shift
  out=$(printf ' %q' "$@")
  # Short commands stay on one line. Long ones are printed one flag per line
  # with a trailing backslash, so they are easy to read and still paste-able.
  if (( ${#prefix} + ${#out} > 90 )); then
    out=''
    for arg in "$@"; do
      quoted=$(printf '%q' "$arg")
      if [[ "$arg" == -* && "$arg" != --install ]]; then
        out+=$' \\\n    '"$quoted"
      else
        out+=" $quoted"
      fi
    done
  fi
  printf '%s%s\n' "$prefix" "$out" >&2
}

# x:   print, then run (read-only commands and commands with their own dry run).
# run: print, then run - unless --dry-run was given, in which case only print.
x()   { echo_cmd '+' "$@"; "$@"; }
run() { if $DRY_RUN; then QUIET=false echo_cmd 'DRY RUN:' "$@"; else x "$@"; fi; }

# Check the Helm version and pick flags that differ between Helm 3 and Helm 4.
helm_setup() {
  need helm
  local version major minor
  version=$(helm version --short 2>/dev/null) || die 'Could not run "helm version"'
  version=${version#v}; version=${version%%+*}
  major=${version%%.*}; minor=${version#*.}; minor=${minor%%.*}
  [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]] || die "Unrecognised Helm version: $version"
  if (( major < 3 || (major == 3 && minor < 13) )); then
    die "Helm $version is too old; this script needs Helm 3.13+ or Helm 4"
  fi
  # Helm 4 renamed --atomic to --rollback-on-failure (the old flag is deprecated).
  if (( major >= 4 )); then
    ROLLBACK_FLAG=--rollback-on-failure
    # Helm 4's default wait strategy ("watcher") can miss the moment a pod
    # becomes Ready and then report "not ready ... context deadline exceeded"
    # although everything is running. "legacy" is Helm 3's polling check.
    WAIT_FLAG=--wait=legacy
  fi
  HELM_VERSION=$version
}

# Resolve the kube context once and build the command prefixes from it, so the
# script never silently talks to a different cluster halfway through.
cluster() {
  [[ -z "${CLUSTER_READY:-}" ]] || return 0
  need kubectl
  if [[ -z "$CONTEXT" ]]; then
    CONTEXT=$(kubectl config current-context) || die 'No current kube context; set CONTEXT or use --context'
  fi
  KC=(kubectl --context "$CONTEXT")
  K=(kubectl --context "$CONTEXT" -n "$NAMESPACE")
  # The same target as trailing flags, for the commands the script prints:
  # "helm upgrade ... --kube-context X -n Y" reads better than flags first.
  KCF=(--context "$CONTEXT")
  KF=(--context "$CONTEXT" -n "$NAMESPACE")
  HF=(--kube-context "$CONTEXT" -n "$NAMESPACE")
  CLUSTER_READY=1
  # Fail early with one clear line instead of a wall of kubectl errors when the
  # context points at a cluster that is deleted, stopped or behind a VPN.
  if ! $DRY_RUN && ! "${KC[@]}" get --raw=/version --request-timeout=10s >/dev/null 2>&1; then
    die "Cannot reach the cluster for context '$CONTEXT'. It may be deleted, stopped or need a VPN. List contexts with: kubectl config get-contexts"
  fi
  log "Context=$CONTEXT namespace=$NAMESPACE release=$RELEASE_NAME"
}

chart_check() {
  [[ -f "$VALUES_FILE" ]] || die "Missing values file: $VALUES_FILE"
  if [[ "$SOURCE" == package ]]; then
    [[ -f "$CHART" ]] || die "Missing chart package: $CHART (run: package --version $CHART_VERSION)"
  else
    [[ -f "$CHART/Chart.yaml" ]] || die "Missing chart: $CHART/Chart.yaml"
  fi
}

namespace() {
  cluster
  if $DRY_RUN; then run kubectl create namespace "$NAMESPACE" "${KCF[@]}"; return; fi
  local found
  found=$("${KC[@]}" get namespace "$NAMESPACE" --ignore-not-found -o name)
  if [[ -n "$found" ]]; then log "Namespace $NAMESPACE already exists"; else x kubectl create namespace "$NAMESPACE" "${KCF[@]}"; fi
}

# Confirms the Secret exists and both keys are non-empty. Values are never printed.
validate_secret() {
  local found result
  found=$("${K[@]}" get secret "$SECRET_NAME" --ignore-not-found -o name)
  [[ -n "$found" ]] || die "Secret $SECRET_NAME not found in namespace $NAMESPACE (run: create-secret)"
  result=$("${K[@]}" get secret "$SECRET_NAME" -o "go-template={{if .data}}{{if and (index .data \"$USERNAME_KEY\") (index .data \"$PASSWORD_KEY\")}}valid{{end}}{{end}}")
  [[ "$result" == valid ]] || die "Secret $SECRET_NAME must contain non-empty keys $USERNAME_KEY and $PASSWORD_KEY"
  log 'Secret keys validated (values hidden)'
}

create_secret() {
  cluster
  if $DRY_RUN; then log "Would create namespace $NAMESPACE and Secret $SECRET_NAME if absent; no credentials requested"; return; fi
  namespace
  local found
  found=$("${K[@]}" get secret "$SECRET_NAME" --ignore-not-found -o name)
  if [[ -n "$found" ]]; then log 'Existing Secret preserved'; validate_secret; return; fi
  # MongoDB only reads the root credentials the first time it initialises an
  # empty data directory. A new Secret would not match an existing volume.
  found=$("${K[@]}" get pvc "$PVC" --ignore-not-found -o name)
  [[ -z "$found" ]] || die "PVC $PVC exists without a Secret. Restore the original credentials, or run destroy-data to start clean."
  [[ -t 0 ]] || die 'create-secret needs an interactive terminal to read the password'
  (
    # Subshell: the password variables and the cleanup trap end with it.
    set +x
    local user password confirm tmp
    read -r -p 'MongoDB username [admin]: ' user
    user=${user:-admin}
    [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || die 'Username may contain letters, digits, dot, underscore and hyphen only. If you pasted several commands at once, run create-secret on its own.'
    read -r -s -p 'MongoDB password (minimum 16 characters): ' password; printf '\n' >&2
    read -r -s -p 'Confirm password: ' confirm; printf '\n' >&2
    [[ ${#password} -ge 16 && "$password" == "$confirm" ]] || die 'Passwords differ or are too short'
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # --from-file keeps the password out of the process list and shell history.
    printf '%s' "$user" > "$tmp/user"
    printf '%s' "$password" > "$tmp/password"
    "${K[@]}" create secret generic "$SECRET_NAME" \
      --from-file="$USERNAME_KEY=$tmp/user" --from-file="$PASSWORD_KEY=$tmp/password"
  )
  validate_secret
}

confirm() {
  $DRY_RUN && return 0
  $YES && return 0
  [[ -t 0 ]] || die 'Confirmation needs an interactive terminal (or --yes for approved automation)'
  local answer
  read -r -p "Type $RELEASE_NAME to confirm $ACTION in $CONTEXT/$NAMESPACE: " answer
  [[ "$answer" == "$RELEASE_NAME" ]] || die 'Cancelled'
}

# Refuse to delete the Secret or PVC while MongoDB could still be using them.
ensure_stopped() {
  local found
  found=$("${K[@]}" get statefulset "$RELEASE_NAME" --ignore-not-found -o name)
  [[ -z "$found" ]] || die 'Uninstall MongoDB (destroy) before deleting its Secret or PVC'
  found=$("${K[@]}" get pod "$POD" --ignore-not-found -o name)
  [[ -z "$found" ]] || die "MongoDB pod $POD still exists"
}

destroy() {
  run helm uninstall "$RELEASE_NAME" --ignore-not-found --wait --timeout "$HELM_TIMEOUT" "${HF[@]}"
  # Hook resources (the helm test pod) are not part of the release, so
  # helm uninstall leaves them behind. Remove a leftover test pod explicitly.
  run kubectl delete pod "$TEST_POD" --ignore-not-found "${KF[@]}"
}
destroy_secret() { run kubectl delete secret "$SECRET_NAME" --ignore-not-found "${KF[@]}"; }
destroy_data()   { run kubectl delete pvc "$PVC" --ignore-not-found "${KF[@]}"; }

# ----------------------------------------------------------------------------
# 5. Actions
# ----------------------------------------------------------------------------
case "$ACTION" in
  preflight)
    helm_setup; cluster
    log "Helm $HELM_VERSION (wait flag: $WAIT_FLAG, failure flag: $ROLLBACK_FLAG)"
    x kubectl version --client
    x kubectl get storageclass "${KCF[@]}" || warn 'Cannot list StorageClasses; ask your administrator for the class name'
    if [[ -f "$CHART_PATH/Chart.yaml" ]]; then log "Chart found: $CHART_PATH"; else warn "Chart not found: $CHART_PATH"; fi
    if [[ -f "$VALUES_FILE" ]]; then log "Values file found: $VALUES_FILE"; else warn "Values file not found: $VALUES_FILE"; fi
    ;;

  create-chart)
    helm_setup
    [[ ! -e "$CHART_PATH" ]] || die "Chart already exists at $CHART_PATH (set CHART_PATH to scaffold somewhere else)"
    run mkdir -p "$(dirname "$CHART_PATH")"
    run helm create "$CHART_PATH"
    log 'Scaffold only: this is a generic nginx example, not MongoDB. Use it to compare structure.'
    ;;

  namespace)       namespace ;;
  create-secret)   create_secret ;;
  validate-secret) cluster; validate_secret ;;

  lint)     helm_setup; chart_check; x helm lint "$CHART" "${V[@]}" --strict ;;
  template) helm_setup; chart_check; x helm template "$RELEASE_NAME" "$CHART" -n "$NAMESPACE" "${V[@]}" ;;
  show)     helm_setup; chart_check; x helm show chart "$CHART"; x helm show values "$CHART" ;;

  package)
    helm_setup
    [[ -f "$CHART_PATH/Chart.yaml" && -f "$VALUES_FILE" ]] || die 'Missing chart or values file'
    x helm lint "$CHART_PATH" "${V[@]}" --strict
    run mkdir -p "$PACKAGE_DIR"
    run helm package "$CHART_PATH" --version "$CHART_VERSION" --destination "$PACKAGE_DIR"
    ;;

  install|deploy|upgrade)
    helm_setup; cluster; chart_check
    if $DRY_RUN; then
      # Helm's own dry run: renders the release and prints it, changes nothing.
      MODE=(--dry-run=client)
    else
      validate_secret
      # --wait: succeed only when the pod is Ready. $ROLLBACK_FLAG: undo the
      # change automatically if it is not Ready within the timeout.
      MODE=("$WAIT_FLAG" "$ROLLBACK_FLAG" --timeout "$HELM_TIMEOUT")
    fi
    case "$ACTION" in
      install) x helm install "$RELEASE_NAME" "$CHART" "${V[@]}" "${MODE[@]}" "${HF[@]}" ;;
      deploy)  x helm upgrade --install "$RELEASE_NAME" "$CHART" "${V[@]}" "${MODE[@]}" --history-max 10 "${HF[@]}" ;;
      upgrade) x helm upgrade "$RELEASE_NAME" "$CHART" "${V[@]}" "${MODE[@]}" --history-max 10 "${HF[@]}" ;;
    esac
    ;;

  validate)
    helm_setup; cluster; validate_secret
    x helm status "$RELEASE_NAME" "${HF[@]}"
    x kubectl rollout status "statefulset/$RELEASE_NAME" --timeout="$HELM_TIMEOUT" "${KF[@]}"
    x kubectl get pods,svc,sts,pvc -l "app.kubernetes.io/instance=$RELEASE_NAME" "${KF[@]}"
    x kubectl get pvc "$PVC" "${KF[@]}"
    ;;

  status|history) helm_setup; cluster; x helm "$ACTION" "$RELEASE_NAME" "${HF[@]}" ;;
  values)         helm_setup; cluster; x helm get values "$RELEASE_NAME" --all "${HF[@]}" ;;
  manifest)       helm_setup; cluster; x helm get manifest "$RELEASE_NAME" "${HF[@]}" ;;
  logs)           cluster; x kubectl logs "$POD" --tail=100 "${KF[@]}" ;;

  test)
    # Runs inside the MongoDB pod, so the password never leaves the cluster:
    # mongosh reads it from the container's own environment.
    cluster
    "${K[@]}" exec "$POD" -- sh -ec 'mongosh --quiet --host 127.0.0.1 --eval '\''const a=db.getSiblingDB("admin"); if(!a.auth(process.env.MONGO_INITDB_ROOT_USERNAME,process.env.MONGO_INITDB_ROOT_PASSWORD)) quit(1); if(a.runCommand({ping:1}).ok!==1) quit(1); print("MongoDB authentication and ping successful");'\'''
    ;;

  seed)
    # Copies the seed script into the pod and runs it there with mongosh. The
    # script authenticates from the pod's own environment, so no password is
    # typed, printed or passed on a command line.
    cluster
    [[ -f "$SEED_FILE" ]] || die "Missing seed file: $SEED_FILE"
    if $DRY_RUN; then log "Would run $SEED_FILE with mongosh inside pod $POD"; exit 0; fi
    log "Loading $SEED_FILE into pod $POD"
    "${K[@]}" exec -i "$POD" -- sh -ec 'cat > /tmp/seed-data.js && mongosh --quiet --host 127.0.0.1 --file /tmp/seed-data.js' < "$SEED_FILE"
    ;;

  helm-test)
    # Runs templates/tests/test-connection.yaml: a pod that connects through
    # the Service, proving DNS, the Service selector and authentication.
    helm_setup; cluster
    x helm test "$RELEASE_NAME" --timeout "$HELM_TIMEOUT" "${HF[@]}"
    ;;

  rollback)
    helm_setup; cluster
    ARGS=(rollback "$RELEASE_NAME")             # no revision = previous revision
    [[ -z "$REVISION" ]] || ARGS+=("$REVISION")
    run helm "${ARGS[@]}" "$WAIT_FLAG" --timeout "$HELM_TIMEOUT" --cleanup-on-fail "${HF[@]}"
    ;;

  destroy)
    helm_setup; cluster; confirm; destroy
    log "Secret $SECRET_NAME and PVC $PVC are kept; data survives a reinstall"
    ;;

  destroy-secret)
    cluster; confirm
    if ! $DRY_RUN; then ensure_stopped; fi
    warn 'Keep the original credentials if you are keeping the database volume'
    destroy_secret
    ;;

  destroy-data)
    cluster; confirm
    if ! $DRY_RUN; then ensure_stopped; fi
    warn 'Deleting the PVC can permanently erase database data'
    destroy_data
    ;;

  destroy-all)
    helm_setup; cluster
    warn 'Removes the release, the PVC (data) and the credentials; the namespace is kept'
    confirm; destroy
    if ! $DRY_RUN; then ensure_stopped; fi
    destroy_data; destroy_secret
    ;;

  # ---- GitOps with Argo CD (Lab 10) -----------------------------------------
  argocd-install)
    # Argo CD is itself installed with Helm - this time from a chart
    # repository on the internet instead of a local chart directory.
    helm_setup; cluster
    [[ -f "$ARGOCD_VALUES" ]] || die "Missing values file: $ARGOCD_VALUES"
    ARGS=(upgrade --install "$ARGOCD_RELEASE" argo/argo-cd -f "$ARGOCD_VALUES")
    [[ -z "$ARGOCD_CHART_VERSION" ]] || ARGS+=(--version "$ARGOCD_CHART_VERSION")
    run helm repo add argo https://argoproj.github.io/argo-helm --force-update
    run helm repo update argo
    run helm "${ARGS[@]}" --create-namespace "$WAIT_FLAG" --timeout "$HELM_TIMEOUT" --kube-context "$CONTEXT" -n "$ARGOCD_NAMESPACE"
    log "Next: ./mongodb-helm.sh argocd-ui   (user admin; see the guide for the initial password)"
    ;;

  argocd-ui)
    cluster
    log "Argo CD UI: http://localhost:$ARGOCD_PORT  (press Ctrl+C to stop)"
    x kubectl port-forward "svc/$ARGOCD_RELEASE-server" "$ARGOCD_PORT:80" --context "$CONTEXT" -n "$ARGOCD_NAMESPACE"
    ;;

  argocd-app)
    helm_setup; cluster
    [[ -f "$ARGOCD_APP_FILE" ]] || die "Missing Application manifest: $ARGOCD_APP_FILE"
    if ! $DRY_RUN; then
      validate_secret
      # One owner per resource: hand over from the Helm CLI to Argo CD cleanly.
      if helm status "$RELEASE_NAME" "${HF[@]}" >/dev/null 2>&1; then
        die "Helm release $RELEASE_NAME still exists. Run: ./mongodb-helm.sh destroy  (the Secret and data are kept)"
      fi
    fi
    run kubectl apply -f "$ARGOCD_APP_FILE" --context "$CONTEXT"
    log "Argo CD now deploys MongoDB from Git. Watch it with: ./mongodb-helm.sh argocd-status"
    ;;

  argocd-status)
    cluster
    x kubectl get application "$ARGOCD_APP" --context "$CONTEXT" -n "$ARGOCD_NAMESPACE"
    x kubectl get pods,svc,sts,pvc "${KF[@]}"
    ;;

  argocd-app-delete)
    cluster; confirm
    run kubectl delete application "$ARGOCD_APP" --ignore-not-found --context "$CONTEXT" -n "$ARGOCD_NAMESPACE"
    log "Secret $SECRET_NAME and PVC $PVC are kept"
    ;;

  argocd-uninstall)
    helm_setup; cluster; confirm
    run helm uninstall "$ARGOCD_RELEASE" --ignore-not-found --wait --timeout "$HELM_TIMEOUT" --kube-context "$CONTEXT" -n "$ARGOCD_NAMESPACE"
    log "The $ARGOCD_NAMESPACE namespace and the Argo CD CRDs are kept; remove them by hand if you want a clean cluster"
    ;;
esac
