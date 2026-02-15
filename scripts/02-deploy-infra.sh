#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Step 2: Deploy infrastructure (OPA + Ollama)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POC_DIR="$(dirname "$SCRIPT_DIR")"

echo "═══════════════════════════════════════════════════════════════"
echo "  ZeroTrustRAG PoC — Step 2: Deploy Infrastructure"
echo "═══════════════════════════════════════════════════════════════"

# ── Deploy OPA ─────────────────────────────────────────────────────
echo ""
echo "Deploying OPA (Open Policy Agent)..."
kubectl apply -f "${POC_DIR}/manifests/opa/configmap.yaml"
kubectl apply -f "${POC_DIR}/manifests/opa/deployment.yaml"
echo "Waiting for OPA rollout..."
kubectl rollout status deployment/opa -n policy-system --timeout=120s
echo "✓ OPA deployed"

# ── Deploy Ollama ──────────────────────────────────────────────────
echo ""
echo "Deploying Ollama (LLM engine with host volume mount)..."
kubectl apply -f "${POC_DIR}/manifests/ollama/deployment.yaml"
echo "Waiting for Ollama rollout..."
kubectl rollout status deployment/ollama -n rag-system --timeout=180s
echo "✓ Ollama deployed"

# ── Pull model if needed ──────────────────────────────────────────
echo ""
echo "Checking Ollama models..."
OLLAMA_POD=$(kubectl get pod -n rag-system -l app=ollama -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")
if [ -n "$OLLAMA_POD" ]; then
    # Wait for Ollama to be ready
    sleep 5
    echo "Pulling tinyllama model (this may take a few minutes on first run)..."
    kubectl exec -n rag-system "$OLLAMA_POD" -- ollama pull tinyllama 2>/dev/null || {
        echo "⚠ Could not pull model — LLM will use fallback responses"
    }
    echo "Available models:"
    kubectl exec -n rag-system "$OLLAMA_POD" -- ollama list 2>/dev/null || echo "  (could not list models)"
fi

echo ""
echo "✓ Step 2 complete — infrastructure deployed"
echo "  OPA: policy-system namespace"
echo "  Ollama: rag-system namespace (volume: /ollama-data)"
