#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 5: Build and deploy Attacker

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 5: Deploy Attacker"
echo "═══════════════════════════════════════════════════════════════"

# Build Docker image
echo "Building zerotrust-rag/attacker:latest..."
docker build -t zerotrust-rag/attacker:latest "${POC_DIR}/src/attacker/"

# Import into k3d
echo "Importing image into k3d cluster..."
k3d image import zerotrust-rag/attacker:latest -c zerotrust-rag

# Apply deployment
echo "Applying Kubernetes manifests..."
kubectl apply -f "${POC_DIR}/manifests/attacker/deployment.yaml"

# Wait for rollout
echo "Waiting for rollout..."
kubectl rollout status deployment/attacker -n attacker-system --timeout=120s

echo ""
echo "✓ Step 5 complete — Attacker deployed"
echo "  Service: attacker.attacker-system.svc.cluster.local:8000"
