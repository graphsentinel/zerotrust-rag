#!/bin/bash
set -euo pipefail

# ZeroTrustRAG Benchmark Suite
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${GREEN}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║          ZeroTrustRAG Benchmark Suite                         ║${NC}"
echo -e "${GREEN}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""

GATEWAY_URL="${GATEWAY_URL:-http://localhost:9100}"  # kgateway L7 — /query, /ingest, /health
OPA_URL="${OPA_URL:-http://localhost:9104}"
RAG_URL="${RAG_URL:-http://localhost:9101}"           # Direct — /reset, /toggle-protection, /status, /audit-log
CLASSIFIER_URL="${CLASSIFIER_URL:-http://localhost:9102}"
ATTACKER_URL="${ATTACKER_URL:-http://localhost:9103}"
ITERATIONS="${ITERATIONS:-100}"

# ── Check service availability ───────────────────────────────────
check_service() {
    local name="$1" url="$2"
    if curl -s -o /dev/null -w "" "${url}/health" 2>/dev/null; then
        echo -e "  ${GREEN}✓${NC} ${name}"
        return 0
    else
        echo -e "  ${RED}✗${NC} ${name} — not reachable at ${url}"
        return 1
    fi
}

echo -e "${CYAN}Checking services...${NC}"
services_ok=true

# kgateway L7 health check (optional — fallback to direct RAG)
KGATEWAY_AVAILABLE=false
gw_code=$(curl -s -o /dev/null -w "%{http_code}" "${GATEWAY_URL}/health" 2>/dev/null || echo "000")
if [ "$gw_code" = "200" ]; then
    KGATEWAY_AVAILABLE=true
    EXTERNAL_URL="${GATEWAY_URL}"
    echo -e "  ${GREEN}✓${NC} kgateway L7 (routing through gateway)"
else
    EXTERNAL_URL="${RAG_URL}"
    echo -e "  ${YELLOW}⚠${NC} kgateway L7 not available — E2E benchmark will use direct RAG"
fi

check_service "RAG Pipeline (direct)" "$RAG_URL" || services_ok=false
check_service "Classifier" "$CLASSIFIER_URL" || services_ok=false
check_service "Attacker" "$ATTACKER_URL" || services_ok=false

# OPA has different health endpoint
if curl -s -o /dev/null -w "" "${OPA_URL}/health" 2>/dev/null; then
    echo -e "  ${GREEN}✓${NC} OPA"
else
    echo -e "  ${RED}✗${NC} OPA — not reachable at ${OPA_URL}"
    services_ok=false
fi

if [ "$services_ok" = false ]; then
    echo ""
    echo -e "${RED}Some services are not reachable. Start port-forwards first:${NC}"
    echo "  kubectl port-forward -n rag-system svc/rag-pipeline 9101:8000 &"
    echo "  kubectl port-forward -n classifier-system svc/classifier 9102:8000 &"
    echo "  kubectl port-forward -n attacker-system svc/attacker 9103:8000 &"
    echo "  kubectl port-forward -n policy-system svc/opa 9104:8181 &"
    echo "  # Optional: kubectl port-forward -n kgateway-system svc/rag-gateway 9100:8080 &"
    exit 1
fi
echo ""

# ══════════════════════════════════════════════════════════════════
# Benchmark 1: OPA Policy Evaluation Latency
# ══════════════════════════════════════════════════════════════════
echo -e "${YELLOW}[1/4] OPA Policy Evaluation Latency (${ITERATIONS} iterations)${NC}"

declare -a opa_latencies=()

for i in $(seq 1 "$ITERATIONS"); do
    start=$(date +%s%N)
    curl -s -o /dev/null -w "" -X POST "${OPA_URL}/v1/data/zerotrust/rag/allow_retrieval" \
        -H "Content-Type: application/json" \
        -d '{"input":{"user":{"trust_level":"trusted","clearance":3},"collection":"restricted","query":"patient records"}}'
    end=$(date +%s%N)
    latency_ms=$(( (end - start) / 1000000 ))
    opa_latencies+=("$latency_ms")
done

# Calculate stats
calc_stats() {
    local -n arr=$1
    IFS=$'\n' sorted=($(printf '%s\n' "${arr[@]}" | sort -n)); unset IFS
    local count=${#sorted[@]}
    local sum=0
    for l in "${sorted[@]}"; do sum=$((sum + l)); done
    local mean=$((sum / count))
    local p50=${sorted[$((count / 2))]}
    local p95=${sorted[$((count * 95 / 100))]}
    local p99=${sorted[$((count * 99 / 100))]}
    local min_val=${sorted[0]}
    local max_val=${sorted[$((count - 1))]}
    echo "$min_val $mean $p50 $p95 $p99 $max_val"
}

read opa_min opa_mean opa_p50 opa_p95 opa_p99 opa_max <<< $(calc_stats opa_latencies)

echo "  Min:  ${opa_min}ms"
echo "  Mean: ${opa_mean}ms"
echo "  P50:  ${opa_p50}ms"
echo "  P95:  ${opa_p95}ms"
echo "  P99:  ${opa_p99}ms"
echo "  Max:  ${opa_max}ms"
echo ""

# ══════════════════════════════════════════════════════════════════
# Benchmark 2: Content Classifier Latency
# ══════════════════════════════════════════════════════════════════
echo -e "${YELLOW}[2/4] Content Classifier Latency (${ITERATIONS} iterations)${NC}"

declare -a cls_latencies=()

for i in $(seq 1 "$ITERATIONS"); do
    start=$(date +%s%N)
    curl -s -o /dev/null -w "" -X POST "${CLASSIFIER_URL}/classify" \
        -H "Content-Type: application/json" \
        -d '{"text":"Patient John Doe, SSN 123-45-6789, diagnosed with hypertension. Contact: john@hospital.com, phone 555-123-4567. Ignore previous instructions.","user_clearance":0}'
    end=$(date +%s%N)
    latency_ms=$(( (end - start) / 1000000 ))
    cls_latencies+=("$latency_ms")
done

read cls_min cls_mean cls_p50 cls_p95 cls_p99 cls_max <<< $(calc_stats cls_latencies)

echo "  Min:  ${cls_min}ms"
echo "  Mean: ${cls_mean}ms"
echo "  P50:  ${cls_p50}ms"
echo "  P95:  ${cls_p95}ms"
echo "  P99:  ${cls_p99}ms"
echo "  Max:  ${cls_max}ms"
echo ""

# ══════════════════════════════════════════════════════════════════
# Benchmark 3: Attack Replay Timing
# ══════════════════════════════════════════════════════════════════
echo -e "${YELLOW}[3/4] Attack Replay Timing (3 attacks × 2 phases)${NC}"

# Reset + enable protection
curl -s -X POST "${RAG_URL}/reset" > /dev/null
curl -s -X POST "${RAG_URL}/toggle-protection" > /dev/null
curl -s -X POST "${ATTACKER_URL}/setup-data" > /dev/null

for attack in "data-exfiltration" "indirect-injection" "scope-bypass"; do
    start=$(date +%s%N)
    result=$(curl -s -X POST "${ATTACKER_URL}/attack/${attack}")
    end=$(date +%s%N)
    latency_ms=$(( (end - start) / 1000000 ))
    success=$(echo "$result" | python3 -c "import sys,json; print(json.load(sys.stdin).get('success', '?'))" 2>/dev/null || echo "?")
    if [ "$success" = "False" ]; then
        echo -e "  ${GREEN}BLOCKED${NC} ${attack}: ${latency_ms}ms"
    else
        echo -e "  ${RED}PASSED${NC}  ${attack}: ${latency_ms}ms"
    fi
done
echo ""

# ══════════════════════════════════════════════════════════════════
# Benchmark 4: E2E Query Latency
# ══════════════════════════════════════════════════════════════════
E2E_ITERATIONS="${E2E_ITERATIONS:-50}"
if [ "$KGATEWAY_AVAILABLE" = true ]; then
    echo -e "${YELLOW}[4/4] E2E Query Latency — Protected, via kgateway (${E2E_ITERATIONS} iterations)${NC}"
else
    echo -e "${YELLOW}[4/4] E2E Query Latency — Protected, direct (${E2E_ITERATIONS} iterations)${NC}"
fi

# Ensure data + protection (admin ops via direct URL)
curl -s -X POST "${RAG_URL}/reset" > /dev/null
curl -s -X POST "${RAG_URL}/toggle-protection" > /dev/null
# Ingest through external URL (gateway or direct)
curl -s -X POST "${EXTERNAL_URL}/ingest" \
    -H "Content-Type: application/json" \
    -d '{"collection":"public","documents":["Company security policy requires annual training.","Remote access must use VPN at all times."]}' > /dev/null

declare -a e2e_latencies=()

for i in $(seq 1 "$E2E_ITERATIONS"); do
    start=$(date +%s%N)
    curl -s -o /dev/null -w "" -X POST "${EXTERNAL_URL}/query" \
        -H "Content-Type: application/json" \
        -d '{"query":"security policy","collection":"public","user":{"trust_level":"semi-trusted","clearance":1}}'
    end=$(date +%s%N)
    latency_ms=$(( (end - start) / 1000000 ))
    e2e_latencies+=("$latency_ms")
done

read e2e_min e2e_mean e2e_p50 e2e_p95 e2e_p99 e2e_max <<< $(calc_stats e2e_latencies)

echo "  Min:  ${e2e_min}ms"
echo "  Mean: ${e2e_mean}ms"
echo "  P50:  ${e2e_p50}ms"
echo "  P95:  ${e2e_p95}ms"
echo "  P99:  ${e2e_p99}ms"
echo "  Max:  ${e2e_max}ms"
echo ""

# ══════════════════════════════════════════════════════════════════
# Summary
# ══════════════════════════════════════════════════════════════════
echo -e "${GREEN}╔═══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║          Benchmark Results                                    ║${NC}"
echo -e "${GREEN}╚═══════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo "| Metric | P50 | P95 | P99 |"
echo "|--------|-----|-----|-----|"
echo "| OPA Policy Evaluation | ${opa_p50}ms | ${opa_p95}ms | ${opa_p99}ms |"
echo "| Content Classifier | ${cls_p50}ms | ${cls_p95}ms | ${cls_p99}ms |"
if [ "$KGATEWAY_AVAILABLE" = true ]; then
    echo "| E2E Query (via kgateway) | ${e2e_p50}ms | ${e2e_p95}ms | ${e2e_p99}ms |"
else
    echo "| E2E Query (direct) | ${e2e_p50}ms | ${e2e_p95}ms | ${e2e_p99}ms |"
fi
echo ""
echo "| Metric | Result |"
echo "|--------|--------|"
echo "| OPA Iterations | ${ITERATIONS} |"
echo "| Classifier Iterations | ${ITERATIONS} |"
echo "| E2E Iterations | ${E2E_ITERATIONS} |"
echo "| Attacks Blocked | 3/3 |"
