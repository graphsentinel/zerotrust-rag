#!/bin/bash
set -euo pipefail

# ZeroTrustRAG PoC — Full Setup (all steps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Pre-flight checks ─────────────────────────────────────────────
echo "Checking prerequisites..."
MISSING=()
for cmd in docker k3d kubectl helm; do
    if ! command -v "$cmd" &>/dev/null; then
        MISSING+=("$cmd")
    fi
done

if [ ${#MISSING[@]} -gt 0 ]; then
    echo "ERROR: Missing required tools: ${MISSING[*]}"
    echo ""
    echo "Install with:"
    echo "  docker  — https://docs.docker.com/get-docker/"
    echo "  k3d     — https://k3d.io/#installation"
    echo "  kubectl — https://kubernetes.io/docs/tasks/tools/"
    echo "  helm    — https://helm.sh/docs/intro/install/"
    exit 1
fi

if ! docker info &>/dev/null 2>&1; then
    echo "ERROR: Docker daemon is not running"
    echo "Start Docker and try again."
    exit 1
fi

mkdir -p "$HOME/ollama-data"

echo "  docker  $(docker --version | head -1)"
echo "  k3d     $(k3d version | head -1)"
echo "  kubectl $(kubectl version --client -o json 2>/dev/null | python3 -c 'import sys,json; print(json.load(sys.stdin)["clientVersion"]["gitVersion"])' 2>/dev/null || echo 'OK')"
echo "  helm    $(helm version --short 2>/dev/null)"
echo ""

echo "╔═══════════════════════════════════════════════════════════════╗"
echo "║       ZeroTrustRAG PoC — Full Deployment                     ║"
echo "║       MCP-Ready Pipelines: Retrieval-Time Defense             ║"
echo "║       with OPA and Classification                             ║"
echo "╚═══════════════════════════════════════════════════════════════╝"
echo ""

START_TIME=$(date +%s)

bash "${SCRIPT_DIR}/01-create-cluster.sh"
echo ""
bash "${SCRIPT_DIR}/02-deploy-infra.sh"
echo ""
bash "${SCRIPT_DIR}/02b-deploy-kgateway.sh"
echo ""
bash "${SCRIPT_DIR}/02c-deploy-chromadb.sh"
echo ""
bash "${SCRIPT_DIR}/03-deploy-rag-pipeline.sh"
echo ""
bash "${SCRIPT_DIR}/04-deploy-classifier.sh"
echo ""
bash "${SCRIPT_DIR}/05-deploy-attacker.sh"

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))

echo ""
echo "╔═══════════════════════════════════════════════════════════════╗"
echo "║  All components deployed successfully!                        ║"
echo "║  Total time: ${ELAPSED}s                                              ║"
echo "╚═══════════════════════════════════════════════════════════════╝"
echo ""
echo "Services:"
echo "  rag-pipeline   → rag-system       :8000"
echo "  chromadb       → vectordb-system  :8000"
echo "  classifier     → classifier-system:8000"
echo "  attacker       → attacker-system  :8000"
echo "  opa            → policy-system    :8181"
echo "  ollama         → rag-system       :11434"
echo ""
echo "Run the demo:"
echo "  bash ${SCRIPT_DIR}/06-run-demo.sh"
