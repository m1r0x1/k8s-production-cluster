# k8s-production-cluster

Production-grade Kubernetes cluster configuration: multi-environment namespaces with resource governance, a sample workload with autoscaling and disruption budgets, network segmentation, least-privilege RBAC and a full monitoring layer based on kube-prometheus-stack.

Runs locally on [kind](https://kind.sigs.k8s.io/) with a single script — every manifest is the same one you would apply to a real cluster.

## Architecture

```mermaid
flowchart TB
    subgraph cluster["Kubernetes cluster (kind, 1 control-plane + 2 workers)"]
        subgraph ingress["ingress-nginx"]
            ing[Ingress Controller]
        end
        subgraph prod["namespace: prod"]
            svc[Service ClusterIP] --> dep[Deployment sample-app x3]
            hpa[HPA 3-10] -.scales.-> dep
            pdb[PDB minAvailable: 2] -.protects.-> dep
            np[NetworkPolicy default-deny] -.restricts.-> dep
        end
        subgraph staging["namespace: staging"]
            sdep[Deployment sample-app x1]
        end
        subgraph monitoring["namespace: monitoring"]
            prom[Prometheus] --> am[Alertmanager]
            graf[Grafana] --> prom
            rules[PrometheusRule] --> prom
        end
    end
    user((User)) --> ing --> svc
    prom -.scrapes.-> dep
    prom -.scrapes.-> sdep
```

## Repository layout

```
namespaces/    Namespace + ResourceQuota + LimitRange (prod / staging / monitoring)
deployments/   Deployment, HPA, PodDisruptionBudget for sample-app
networking/    Ingress, Services, NetworkPolicies (default-deny + explicit allows)
rbac/          ServiceAccounts, Role/ClusterRole, bindings (least privilege)
monitoring/    kube-prometheus-stack Helm values, PrometheusRule, Grafana dashboard
scripts/       setup.sh — bootstrap the whole cluster on kind
```

## Quickstart

Prerequisites: `docker`, `kind` >= 0.22, `kubectl` >= 1.29, `helm` >= 3.14.

```bash
git clone https://github.com/m1r0x1/k8s-production-cluster.git
cd k8s-production-cluster
./scripts/setup.sh
```

The script will:

1. Create a 3-node kind cluster (`kind-config.yaml`).
2. Install ingress-nginx and metrics-server.
3. Apply namespaces, RBAC, workloads and network policies.
4. Install kube-prometheus-stack with the values from `monitoring/`.

Verify:

```bash
kubectl get pods -A
curl -H "Host: app.local" http://localhost/
# Grafana (admin / prom-operator by default):
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
```

Tear down:

```bash
kind delete cluster --name production-like
```

## Design decisions

- **ResourceQuota + LimitRange in every namespace** — no pod runs without requests/limits; quotas cap blast radius per environment.
- **Default-deny NetworkPolicy** — traffic is allowed explicitly (ingress-nginx -> app, monitoring -> scrape targets, DNS egress).
- **PDB `minAvailable: 2`** with 3+ replicas — node drains never take the app below quorum.
- **HPA on CPU and memory** — with `behavior` tuned to scale up fast, scale down slowly.
- **RBAC** — a deploy ServiceAccount that can only touch workloads in `prod`, and a read-only ClusterRole for humans.
- **CI validation** — every PR runs `yamllint` and `kubeconform` (schema validation against the target K8s version).
