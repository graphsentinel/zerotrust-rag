#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 2b: Deploy kgateway (CNCF Sandbox)
# Installs Gateway API CRDs + kgateway helm chart + applies HTTPRoutes

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 2b: Deploy kgateway (CNCF Sandbox)"
echo "═══════════════════════════════════════════════════════════════"

# ── Check prerequisites ──────────────────────────────────────────
if ! command -v helm &>/dev/null; then
    echo "✗ helm is required but not installed"
    echo "  Install: https://helm.sh/docs/intro/install/"
    exit 1
fi

# ── Install Gateway API CRDs ────────────────────────────────────
GATEWAY_API_VERSION="v1.2.1"
echo ""
echo "Installing Gateway API CRDs (${GATEWAY_API_VERSION})..."
if kubectl get crd gateways.gateway.networking.k8s.io &>/dev/null; then
    echo "✓ Gateway API CRDs already installed"
else
    kubectl apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"
    echo "✓ Gateway API CRDs installed"
fi

# ── Install kgateway CRDs ─────────────────────────────────────
KGATEWAY_VERSION="2.0.0"
echo ""
echo "Installing kgateway CRDs (v${KGATEWAY_VERSION})..."
if helm status kgateway-crds -n kgateway-system &>/dev/null; then
    echo "✓ kgateway CRDs already installed"
else
    helm install kgateway-crds oci://cr.kgateway.dev/kgateway-dev/charts/kgateway-crds \
        --namespace kgateway-system \
        --create-namespace \
        --version "v${KGATEWAY_VERSION}"
    echo "✓ kgateway CRDs installed"
fi

# ── Install kgateway via Helm ───────────────────────────────────
echo ""
echo "Installing kgateway (v${KGATEWAY_VERSION}) via Helm..."
if helm status kgateway -n kgateway-system &>/dev/null; then
    echo "✓ kgateway already installed"
else
    # kgateway uses OCI registry (not traditional helm repo)
    helm install kgateway oci://cr.kgateway.dev/kgateway-dev/charts/kgateway \
        --namespace kgateway-system \
        --create-namespace \
        --version "v${KGATEWAY_VERSION}" \
        --wait \
        --timeout 300s
    echo "✓ kgateway installed"
fi

# Wait for kgateway controller
echo ""
echo "Waiting for kgateway controller..."
kubectl rollout status deployment/kgateway -n kgateway-system --timeout=120s 2>/dev/null || {
    echo "⚠ kgateway controller rollout — checking pods..."
    kubectl get pods -n kgateway-system
}

# ── Apply HTTPRoutes ────────────────────────────────────────────
echo ""
echo "Applying Gateway + HTTPRoutes..."
kubectl apply -f "${POC_DIR}/manifests/kgateway/httproutes.yaml"

# Wait for Gateway to be programmed
echo ""
echo "Waiting for Gateway to be Programmed..."
for i in $(seq 1 30); do
    status=$(kubectl get gateway rag-gateway -n kgateway-system -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || echo "")
    if [ "$status" = "True" ]; then
        echo "✓ Gateway Programmed"
        break
    fi
    if [ "$i" -eq 30 ]; then
        echo "⚠ Gateway not yet Programmed after 30s — may need more time"
        kubectl get gateway -n kgateway-system
    fi
    sleep 1
done

# Wait for gateway proxy pod
echo ""
echo "Waiting for gateway proxy pod..."
kubectl wait --for=condition=Ready pod -l gateway.networking.k8s.io/gateway-name=rag-gateway \
    -n kgateway-system --timeout=120s 2>/dev/null || {
    echo "⚠ Gateway proxy pod not ready — checking..."
    kubectl get pods -n kgateway-system
}

# ── Verify HTTPRoutes ───────────────────────────────────────────
echo ""
echo "HTTPRoutes:"
kubectl get httproutes -A 2>/dev/null || echo "  (no httproutes found)"

echo ""
echo "✓ Step 2b complete — kgateway deployed"
echo "  Gateway:    rag-gateway (kgateway-system)"
echo "  Proxy:      svc/rag-gateway:8080"
echo "  HTTPRoutes: rag-pipeline-routes, classifier-internal-route"
