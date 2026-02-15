#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 3: Build and deploy RAG Pipeline

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 3: Deploy RAG Pipeline"
echo "═══════════════════════════════════════════════════════════════"

# Build Docker image
echo "Building zerotrust-rag/rag-pipeline:latest..."
docker build -t zerotrust-rag/rag-pipeline:latest "${POC_DIR}/src/rag-pipeline/"

# Import into k3d
echo "Importing image into k3d cluster..."
k3d image import zerotrust-rag/rag-pipeline:latest -c zerotrust-rag

# Apply deployment
echo "Applying Kubernetes manifests..."
kubectl apply -f "${POC_DIR}/manifests/rag-pipeline/deployment.yaml"

# Wait for rollout
echo "Waiting for rollout..."
kubectl rollout status deployment/rag-pipeline -n rag-system --timeout=120s

echo ""
echo "✓ Step 3 complete — RAG Pipeline deployed"
echo "  Service: rag-pipeline.rag-system.svc.cluster.local:8000"
