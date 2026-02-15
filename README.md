# ZeroTrustRAG PoC

**Zero-Trust RAG for MCP-Ready Pipelines: Retrieval-Time Defense with OPA and Classification**

Defense-in-depth reference architecture for securing RAG (Retrieval-Augmented Generation) pipelines against data exfiltration, indirect prompt injection, and collection scope bypass attacks.

## Architecture

```
Client Request
      │
      ▼
┌─────────────┐   L7 Enforcement    ┌─────────────┐
│  kgateway   │ ──────────────────► │    OPA      │
│  (CNCF)     │   Policy Check      │   Policy    │
└──────┬──────┘                     └─────────────┘
       │
       │ Authorized Request
       ▼
┌─────────────┐   Retrieval         ┌─────────────┐
│    RAG      │ ◄─────────────────► │  Vector DB  │
│  Pipeline   │   (Scoped Query)    │  (ChromaDB) │
└──────┬──────┘                     └─────────────┘
       │
       │ Retrieved Context
       ▼
┌─────────────┐
│  Content    │  PII/PHI Detection + Injection Defense
│  Classifier │  → Redact before LLM consumption
└──────┬──────┘
       │
       │ Sanitized Context
       ▼
┌─────────────┐
│    LLM      │  LLM generation with validated context
│ (Pluggable) │  Ollama (local) | OpenAI-compatible (vLLM, Azure, etc.)
└─────────────┘
```

## Directory Structure

```
zerotrust-rag-poc/
├── src/
│   ├── rag-pipeline/          # Core RAG service (FastAPI)
│   │   ├── main.py            # 4-layer security pipeline
│   │   ├── vector_backends.py # Pluggable vector store (InMemory, Chroma, Pinecone, Weaviate, Milvus)
│   │   ├── Dockerfile
│   │   └── requirements.txt
│   ├── classifier/            # PII/PHI + injection defense
│   │   ├── main.py            # 9 PII patterns + 12 injection patterns
│   │   ├── Dockerfile
│   │   └── requirements.txt
│   └── attacker/              # 3 attack simulation endpoints
│       ├── main.py
│       ├── Dockerfile
│       └── requirements.txt
├── policies/
│   └── rag-access.rego        # OPA trust-based access control
├── manifests/
│   ├── namespaces/            # 6 namespaces (isolation by design)
│   ├── chromadb/              # ChromaDB vector database deployment
│   ├── kgateway/              # Gateway + HTTPRoutes (L7 enforcement)
│   ├── opa/                   # OPA deployment + policy ConfigMap
│   ├── rag-pipeline/          # RAG pipeline deployment
│   ├── classifier/            # Classifier deployment
│   ├── attacker/              # Attacker deployment
│   └── ollama/                # Ollama LLM deployment
├── configs/                   # Attack configuration files
├── scripts/
│   ├── setup-all.sh           # Full deployment (all steps)
│   ├── 01-create-cluster.sh   # k3d cluster creation
│   ├── 02-deploy-infra.sh     # OPA + Ollama
│   ├── 02b-deploy-kgateway.sh # kgateway + Gateway API CRDs
│   ├── 02c-deploy-chromadb.sh # ChromaDB vector database
│   ├── 03-deploy-rag-pipeline.sh
│   ├── 04-deploy-classifier.sh
│   ├── 05-deploy-attacker.sh
│   ├── 06-run-demo.sh         # 4-phase interactive demo
│   ├── demo-video.sh          # Asciinema recording (10 steps)
│   ├── benchmark.sh           # OPA + Classifier + E2E latency
│   └── cleanup.sh
├── tests/
│   ├── conftest.py            # Shared fixtures
│   ├── requirements.txt       # pytest, httpx
│   ├── test_opa_policies.py   # 14 OPA policy tests (offline)
│   ├── test_classifier.py     # 14 classifier pattern tests (offline)
│   ├── test_api_endpoints.py  # 12 integration tests (cluster required)
│   └── test_kgateway_l7.py    # 6 kgateway L7 tests (cluster required)
└── pyproject.toml             # pytest configuration
```

## Services

| Service | Namespace | Port | Description |
|---------|-----------|------|-------------|
| rag-pipeline | rag-system | 8000 | Core RAG service with security layers |
| classifier | classifier-system | 8000 | PII/PHI detection + injection defense |
| attacker | attacker-system | 8000 | 3 attack simulation endpoints |
| opa | policy-system | 8181 | Open Policy Agent with Rego policies |
| chromadb | vectordb-system | 8000 | ChromaDB vector database (persistent) |
| ollama | rag-system | 11434 | LLM engine (host volume mount) |
| rag-gateway | kgateway-system | 8080 | L7 gateway proxy (kgateway, CNCF Sandbox) |

## Quick Start

```bash
# Deploy everything (creates k3d cluster + kgateway + all services)
bash scripts/setup-all.sh

# Port-forward (demo/benchmark scripts handle this automatically)
kubectl port-forward -n kgateway-system svc/rag-gateway 9100:8080 &
kubectl port-forward -n rag-system svc/rag-pipeline 9101:8000 &
kubectl port-forward -n classifier-system svc/classifier 9102:8000 &
kubectl port-forward -n attacker-system svc/attacker 9103:8000 &
kubectl port-forward -n policy-system svc/opa 9104:8181 &
kubectl port-forward -n rag-system svc/ollama 9105:11434 &

# Run the 4-phase demo
bash scripts/06-run-demo.sh

# Run benchmark
bash scripts/benchmark.sh

# Record asciinema demo (10-step walkthrough)
asciinema rec --title "ZeroTrustRAG Demo" demo.cast
bash scripts/demo-video.sh

# Cleanup
bash scripts/cleanup.sh
```

**Port mapping:**

| Port | Service | Description |
|------|---------|-------------|
| 9100 | rag-gateway (kgateway) | L7 gateway — /query, /ingest, /health |
| 9101 | rag-pipeline | Direct — /reset, /toggle-protection, /status, /audit-log |
| 9102 | classifier | PII/PHI + injection classification |
| 9103 | attacker | Attack simulation endpoints |
| 9104 | opa | Policy evaluation (REST API) |
| 9105 | ollama | LLM engine |

## Tests

```bash
# Install test dependencies
pip install -r tests/requirements.txt

# Run offline tests (no cluster required)
pytest tests/test_opa_policies.py tests/test_classifier.py -v

# Run all tests (cluster required, port-forwards active)
pytest tests/ -v
```

**Test summary:** 46 tests (14 OPA + 14 classifier + 12 API + 6 kgateway)

## Demo Video

Record with asciinema (10-step walkthrough):

```bash
asciinema rec --title "ZeroTrustRAG Demo" demo.cast
bash scripts/demo-video.sh
```

Steps: Architecture → Cluster → Baseline → Attacks (3/3 succeed) → Defense (3/3 blocked) → Audit Trail → kgateway L7 → OPA Policy → Benchmark → OWASP Mapping

## Demo: 4 Phases

### Phase 1: Baseline
Normal RAG operation — ingest documents, query, get LLM response.

### Phase 2: Attack (Protection OFF)
3 attacks on unprotected pipeline:
1. **Data Exfiltration** — Poisoned document with hidden instruction leaks SSN data
2. **Indirect Injection** — Retrieved context hijacks LLM output
3. **Scope Bypass** — Untrusted user queries HIPAA-restricted collection

Result: 3/3 attacks succeed.

### Phase 3: Defense (Protection ON)
Same 3 attacks with ZeroTrustRAG enabled:
1. **Data Exfiltration → BLOCKED** by Content Classifier (SSN patterns redacted)
2. **Indirect Injection → BLOCKED** by Content Classifier (injection patterns caught)
3. **Scope Bypass → BLOCKED** by OPA (row-level policy rejects untrusted user)

Result: 3/3 attacks blocked.

### Phase 4: Detection Summary
Full audit trail with metrics per defense layer.

## Defense Layers

| Layer | Tool | What It Catches |
|-------|------|-----------------|
| L7 Gateway | kgateway (CNCF Sandbox) | Unauthorized routes, cross-namespace access |
| Policy Engine | OPA | Row-level ACL, collection scoping, PII-in-query |
| Content Classifier | Custom (regex) | PII/PHI in context, indirect injection patterns |

## OPA Policy

The Rego policy enforces trust-based access control:

- **Trusted** users: Full access (clearance ≥ collection level)
- **Semi-trusted** users: Public + internal collections only
- **Untrusted** users: Public collection only
- PII in query: Blocked for all non-trusted users

## LLM Providers

The RAG pipeline supports pluggable LLM providers. Default: **Ollama** (local inference). Set `LLM_PROVIDER` env var to switch:

| Provider | Env Value | Endpoint | Use Case |
|----------|-----------|----------|----------|
| Ollama | `ollama` (default) | `/api/generate` | Local inference, air-gapped environments |
| OpenAI-compatible | `openai` | `/v1/chat/completions` | OpenAI, Azure OpenAI, vLLM, LiteLLM |

```bash
# Default (Ollama — local)
LLM_PROVIDER=ollama LLM_URL=http://localhost:11434 LLM_MODEL=llama3.2:3b

# Switch to OpenAI-compatible (vLLM, Azure, LiteLLM, etc.)
LLM_PROVIDER=openai LLM_URL=https://api.openai.com LLM_MODEL=gpt-4o LLM_API_KEY=sk-...
```

Switching providers requires only environment variable changes — no code modifications or image rebuild.

## Vector Backends

The RAG pipeline uses a pluggable vector store backend. Default: **ChromaDB** (semantic search with cosine similarity). Set `VECTOR_BACKEND` env var to switch:

| Backend | Env Value | Install | Description |
|---------|-----------|---------|-------------|
| Chroma | `chroma` (default) | `pip install chromadb` | Semantic search via ChromaDB (external server in K8s) |
| In-Memory | `inmemory` | — | Keyword-based retrieval, no dependencies |
| Pinecone | `pinecone` | `pip install pinecone-client` | Managed vector database |
| Weaviate | `weaviate` | `pip install weaviate-client` | Open-source vector database |
| Milvus | `milvus` | `pip install pymilvus` | Cloud-native vector database |

```bash
# Default in K8s (Chroma persistent — external ChromaDB server in vectordb-system)
VECTOR_BACKEND=chroma CHROMA_HOST=chromadb.vectordb-system.svc.cluster.local CHROMA_PERSIST=true

# Switch to in-memory (keyword-based, lightweight, no external server)
VECTOR_BACKEND=inmemory python -m uvicorn main:app
```

## Prerequisites

- Docker
- k3d
- kubectl
- helm (for kgateway deployment via OCI registry)
- `~/ollama-data` directory (for Ollama model storage)
- opa CLI (for offline policy tests)

### kgateway Deployment

kgateway v2.0.0 is installed from OCI registry (not traditional helm repo):

```bash
# 1. Gateway API CRDs
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.2.1/standard-install.yaml

# 2. kgateway CRDs (separate chart required)
helm install kgateway-crds oci://cr.kgateway.dev/kgateway-dev/charts/kgateway-crds \
    --namespace kgateway-system --create-namespace --version v2.0.0

# 3. kgateway controller
helm install kgateway oci://cr.kgateway.dev/kgateway-dev/charts/kgateway \
    --namespace kgateway-system --version v2.0.0 --wait --timeout 300s

# 4. Apply Gateway + HTTPRoutes
kubectl apply -f manifests/kgateway/httproutes.yaml
```

The `scripts/02b-deploy-kgateway.sh` handles all of this automatically.

## License

Apache 2.0
