#!/usr/bin/env bash
# Bootstrap a production-like Kubernetes cluster on kind.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="production-like"
KPS_VERSION="58.2.2"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

for bin in docker kind kubectl helm; do
  command -v "$bin" >/dev/null 2>&1 || { echo "ERROR: '$bin' is required but not installed." >&2; exit 1; }
done

if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  log "Cluster '$CLUSTER_NAME' already exists, skipping creation"
else
  log "Creating kind cluster '$CLUSTER_NAME'"
  kind create cluster --config "$REPO_ROOT/kind-config.yaml" --wait 120s
fi

kubectl cluster-info --context "kind-$CLUSTER_NAME"

log "Installing ingress-nginx"
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.10.1/deploy/static/provider/kind/deploy.yaml
kubectl -n ingress-nginx wait --for=condition=Ready pod \
  --selector=app.kubernetes.io/component=controller --timeout=180s

log "Installing metrics-server (required by HPA)"
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.1/components.yaml
# kind has no valid kubelet certs — allow insecure TLS for the demo cluster.
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

log "Applying namespaces (quotas + limit ranges)"
kubectl apply -f "$REPO_ROOT/namespaces/"

log "Applying RBAC"
kubectl apply -f "$REPO_ROOT/rbac/"

log "Deploying sample-app (Deployment + HPA + PDB)"
kubectl apply -f "$REPO_ROOT/deployments/"

log "Applying networking (Services, Ingress, NetworkPolicies)"
kubectl apply -f "$REPO_ROOT/networking/"

log "Installing kube-prometheus-stack $KPS_VERSION"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update >/dev/null
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --version "$KPS_VERSION" \
  -f "$REPO_ROOT/monitoring/kube-prometheus-stack-values.yaml" \
  --wait --timeout 10m

log "Applying custom PrometheusRule"
kubectl apply -f "$REPO_ROOT/monitoring/prometheus-rules.yaml"

log "Provisioning Grafana dashboard via ConfigMap sidecar"
kubectl -n monitoring create configmap sample-app-dashboard \
  --from-file=sample-app.json="$REPO_ROOT/monitoring/grafana-dashboard-sample-app.json" \
  --dry-run=client -o yaml | kubectl label -f - grafana_dashboard=1 --local -o yaml | kubectl apply -f -

log "Waiting for sample-app rollout"
kubectl -n prod rollout status deployment/sample-app --timeout=180s

cat <<'EOF'

Cluster is ready.

  App:      curl -H "Host: app.local" http://localhost/
  Grafana:  kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
            (admin / prom-operator)
  Teardown: kind delete cluster --name production-like

EOF
