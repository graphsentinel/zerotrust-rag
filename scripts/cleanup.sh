#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Cleanup

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Cleanup"
echo "═══════════════════════════════════════════════════════════════"

# Kill any port-forwards
echo "Killing port-forward processes..."
pkill -f "kubectl port-forward.*zerotrust" 2>/dev/null || true
pkill -f "kubectl port-forward.*rag-system" 2>/dev/null || true
pkill -f "kubectl port-forward.*classifier-system" 2>/dev/null || true
pkill -f "kubectl port-forward.*attacker-system" 2>/dev/null || true
pkill -f "kubectl port-forward.*policy-system" 2>/dev/null || true

# Delete k3d cluster
if k3d cluster list 2>/dev/null | grep -q "zerotrust-rag"; then
    echo "Deleting k3d cluster 'zerotrust-rag'..."
    k3d cluster delete zerotrust-rag
    echo "✓ Cluster deleted"
else
    echo "Cluster 'zerotrust-rag' not found"
fi

# Remove Docker images
echo "Removing Docker images..."
docker rmi zerotrust-rag/rag-pipeline:latest 2>/dev/null || true
docker rmi zerotrust-rag/classifier:latest 2>/dev/null || true
docker rmi zerotrust-rag/attacker:latest 2>/dev/null || true

echo ""
echo "✓ Cleanup complete"
