#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 1: Create k3d cluster
# Cluster: zerotrust-rag (with ollama-data host mount, traefik disabled)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 1: Create k3d Cluster"
echo "═══════════════════════════════════════════════════════════════"

# Check if cluster already exists
if k3d cluster list 2>/dev/null | grep -q "zerotrust-rag"; then
    echo "✓ Cluster 'zerotrust-rag' already exists"
    kubectl config use-context k3d-zerotrust-rag
else
    echo "Creating k3d cluster 'zerotrust-rag'..."
    k3d cluster create zerotrust-rag \
        --servers 1 \
        --agents 0 \
        --no-lb \
        --k3s-arg "--disable=traefik@server:0" \
        --volume "$HOME/ollama-data:/ollama-data" \
        --wait

    echo "✓ Cluster created"
fi

# Apply namespaces
echo "Applying namespaces..."
kubectl apply -f "${POC_DIR}/manifests/namespaces/namespaces.yaml"

echo ""
echo "✓ Step 1 complete — cluster ready"
echo "  Namespaces: rag-system, classifier-system, attacker-system, policy-system, kgateway-system"
kubectl get namespaces -l app.kubernetes.io/part-of=zerotrust-rag
