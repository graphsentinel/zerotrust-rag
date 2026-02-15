#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 4: Build and deploy Content Classifier

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 4: Deploy Content Classifier"
echo "═══════════════════════════════════════════════════════════════"

# Build Docker image
echo "Building zerotrust-rag/classifier:latest..."
docker build -t zerotrust-rag/classifier:latest "${POC_DIR}/src/classifier/"

# Import into k3d
echo "Importing image into k3d cluster..."
k3d image import zerotrust-rag/classifier:latest -c zerotrust-rag

# Apply deployment
echo "Applying Kubernetes manifests..."
kubectl apply -f "${POC_DIR}/manifests/classifier/deployment.yaml"

# Wait for rollout
echo "Waiting for rollout..."
kubectl rollout status deployment/classifier -n classifier-system --timeout=120s

echo ""
echo "✓ Step 4 complete — Content Classifier deployed"
echo "  Service: classifier.classifier-system.svc.cluster.local:8000"
