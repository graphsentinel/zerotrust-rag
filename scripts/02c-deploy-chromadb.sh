#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 2c: Deploy ChromaDB Vector Database

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "==============================================================="
echo "  ZeroTrustRAG PoC — Step 2c: Deploy ChromaDB"
echo "==============================================================="

# Apply deployment
echo "Applying ChromaDB manifests..."
kubectl apply -f "${POC_DIR}/manifests/chromadb/deployment.yaml"

# Wait for rollout
echo "Waiting for ChromaDB rollout..."
kubectl rollout status deployment/chromadb -n vectordb-system --timeout=120s

# Wait for readiness
echo "Waiting for ChromaDB to be ready..."
kubectl wait --for=condition=ready pod -l app=chromadb -n vectordb-system --timeout=60s

echo ""
echo "✓ Step 2c complete — ChromaDB deployed"
echo "  Service: chromadb.vectordb-system.svc.cluster.local:8000"
