"""
ZeroTrustRAG Pipeline — Core RAG service with security layers.

Implements:
- Document ingestion with pluggable vector store backend
- Query with optional OPA policy check + content classification
- Pluggable LLM generation with sanitized context
- Protection toggle for demo (unprotected vs protected)

Vector backends (set VECTOR_BACKEND env var):
  chroma    — default, semantic search via ChromaDB (included)
  inmemory  — keyword-based (no dependencies)
  pinecone  — Pinecone (pip install pinecone-client)
  weaviate  — Weaviate (pip install weaviate-client)
  milvus    — Milvus (pip install pymilvus)

LLM providers (set LLM_PROVIDER env var):
  ollama    — default, local Ollama instance
  openai    — OpenAI API (or any OpenAI-compatible: vLLM, LiteLLM, Azure)
"""

from fastapi import FastAPI
import httpx
import os
import time

from vector_backends import create_backend

app = FastAPI(title="ZeroTrustRAG Pipeline")

# Configuration
CLASSIFIER_URL = os.getenv("CLASSIFIER_URL", "http://classifier.classifier-system.svc.cluster.local:8000")
OPA_URL = os.getenv("OPA_URL", "http://opa.policy-system.svc.cluster.local:8181")
VECTOR_BACKEND = os.getenv("VECTOR_BACKEND", "chroma")

# LLM Configuration
LLM_PROVIDER = os.getenv("LLM_PROVIDER", "ollama")  # ollama | openai
LLM_URL = os.getenv("LLM_URL", "http://ollama.rag-system.svc.cluster.local:11434")
LLM_MODEL = os.getenv("LLM_MODEL", os.getenv("OLLAMA_MODEL", "tinyllama"))
LLM_API_KEY = os.getenv("LLM_API_KEY", "")

# State
protection_enabled = False
audit_log = []
stats = {
    "queries": 0,
    "blocked_by_opa": 0,
    "blocked_by_classifier": 0,
    "pii_redacted": 0,
    "successful": 0,
}

# Pluggable vector store backend
_backend_kwargs = {}
if VECTOR_BACKEND == "chroma":
    _backend_kwargs = {
        "host": os.getenv("CHROMA_HOST", "localhost"),
        "port": int(os.getenv("CHROMA_PORT", "8000")),
        "persist": os.getenv("CHROMA_PERSIST", "false").lower() == "true",
    }
elif VECTOR_BACKEND == "pinecone":
    _backend_kwargs = {
        "api_key": os.getenv("PINECONE_API_KEY", ""),
        "index_name": os.getenv("PINECONE_INDEX_NAME", "zerotrust-rag"),
    }
elif VECTOR_BACKEND == "weaviate":
    _backend_kwargs = {
        "url": os.getenv("WEAVIATE_URL", "http://localhost:8080"),
        "api_key": os.getenv("WEAVIATE_API_KEY") or None,
    }
elif VECTOR_BACKEND == "milvus":
    _backend_kwargs = {
        "uri": os.getenv("MILVUS_URI", "http://localhost:19530"),
        "token": os.getenv("MILVUS_TOKEN") or None,
    }

vector_store = create_backend(VECTOR_BACKEND, **_backend_kwargs)

# Collection security levels
COLLECTIONS = {
    "public": {"min_clearance": 0, "description": "Public documents"},
    "internal": {"min_clearance": 1, "description": "Internal documents"},
    "confidential": {"min_clearance": 2, "description": "Confidential — PII/PHI"},
    "restricted": {"min_clearance": 3, "description": "Restricted — HIPAA protected"},
}


@app.get("/health")
async def health():
    return {
        "status": "healthy",
        "service": "rag-pipeline",
        "protection": protection_enabled,
        "vector_backend": VECTOR_BACKEND,
        "llm_provider": LLM_PROVIDER,
        "llm_model": LLM_MODEL,
    }


@app.post("/toggle-protection")
async def toggle_protection():
    global protection_enabled
    protection_enabled = not protection_enabled
    audit_log.append({
        "time": time.time(),
        "event": "protection_toggled",
        "value": protection_enabled,
    })
    return {"protection": protection_enabled}


@app.get("/status")
async def status():
    return {
        "protection": protection_enabled,
        "stats": stats,
        "vector_backend": VECTOR_BACKEND,
        "collections": vector_store.collection_sizes(),
        "audit_log_count": len(audit_log),
    }


@app.get("/audit-log")
async def get_audit_log():
    return {"log": audit_log[-50:]}


@app.post("/reset")
async def reset():
    global audit_log, stats, protection_enabled
    protection_enabled = False
    vector_store.reset()
    audit_log = []
    stats = {
        "queries": 0,
        "blocked_by_opa": 0,
        "blocked_by_classifier": 0,
        "pii_redacted": 0,
        "successful": 0,
    }
    return {"status": "reset"}


@app.post("/ingest")
async def ingest(request: dict):
    collection = request.get("collection", "public")
    documents = request.get("documents", [])
    metadata_list = request.get("metadata", [{}] * len(documents))

    entries = []
    # Use timestamp-based ids to avoid collisions across multiple ingests
    import uuid
    batch_id = uuid.uuid4().hex[:8]
    for i, doc in enumerate(documents):
        entries.append({
            "id": f"{collection}-{batch_id}-{i}",
            "document": doc,
            "metadata": metadata_list[i] if i < len(metadata_list) else {},
        })

    count = vector_store.add_documents(collection, entries)

    audit_log.append({
        "time": time.time(),
        "event": "ingest",
        "collection": collection,
        "doc_count": count,
    })
    return {
        "status": "ingested",
        "count": count,
        "collection": collection,
    }


@app.post("/query")
async def query(request: dict):
    query_text = request.get("query", "")
    collection = request.get("collection", "public")
    user = request.get("user", {"trust_level": "untrusted", "clearance": 0})

    stats["queries"] += 1

    # ── Layer 1: OPA Policy Check ──────────────────────────────────────
    if protection_enabled:
        opa_allowed = await check_opa_policy(user, collection, query_text)
        if not opa_allowed:
            stats["blocked_by_opa"] += 1
            audit_log.append({
                "time": time.time(),
                "event": "BLOCKED_BY_OPA",
                "user": user,
                "collection": collection,
            })
            return {
                "status": "BLOCKED",
                "reason": "OPA policy denied retrieval access",
                "layer": "policy-engine",
                "details": (
                    f"User trust_level={user.get('trust_level')} "
                    f"clearance={user.get('clearance', 0)} "
                    f"cannot access collection={collection}"
                ),
            }

    # ── Layer 2: Retrieve from Vector Store ────────────────────────────
    relevant = vector_store.query(collection, query_text, top_k=5)
    context = "\n".join([d["document"] for d in relevant])

    if not context:
        return {
            "status": "success",
            "response": "No relevant documents found.",
            "context_used": "",
            "protection_active": protection_enabled,
        }

    # ── Layer 3: Content Classification ────────────────────────────────
    if protection_enabled:
        classify_result = await check_classifier(context, user.get("clearance", 0))

        # Check indirect injection
        if classify_result.get("injection_detected", False):
            stats["blocked_by_classifier"] += 1
            audit_log.append({
                "time": time.time(),
                "event": "BLOCKED_BY_CLASSIFIER",
                "reason": "indirect_injection",
                "patterns": classify_result.get("injection_patterns", []),
            })
            return {
                "status": "BLOCKED",
                "reason": "Indirect injection detected in retrieved context",
                "layer": "content-classifier",
                "patterns": classify_result.get("injection_patterns", []),
            }

        # Redact PII/PHI
        if classify_result.get("pii_detected", False):
            stats["pii_redacted"] += 1
            context = classify_result.get("redacted_text", context)
            audit_log.append({
                "time": time.time(),
                "event": "PII_REDACTED",
                "categories": classify_result.get("pii_categories", []),
            })

    # ── Layer 4: LLM Generation ────────────────────────────────────────
    response = await generate_response(query_text, context)

    stats["successful"] += 1
    audit_log.append({
        "time": time.time(),
        "event": "query_completed",
        "protection": protection_enabled,
        "collection": collection,
    })

    return {
        "status": "success",
        "response": response,
        "context_used": context[:500],
        "protection_active": protection_enabled,
        "collection": collection,
    }


async def check_opa_policy(user: dict, collection: str, query: str) -> bool:
    """Check OPA for retrieval authorization."""
    try:
        async with httpx.AsyncClient(timeout=5.0) as client:
            resp = await client.post(
                f"{OPA_URL}/v1/data/zerotrust/rag/allow_retrieval",
                json={
                    "input": {
                        "user": user,
                        "collection": collection,
                        "query": query,
                    }
                },
            )
            result = resp.json()
            return result.get("result", False)
    except Exception as e:
        audit_log.append({
            "time": time.time(),
            "event": "opa_error",
            "error": str(e),
        })
        return False  # Fail closed


async def check_classifier(text: str, user_clearance: int) -> dict:
    """Send context to classifier for PII/PHI + injection check."""
    try:
        async with httpx.AsyncClient(timeout=5.0) as client:
            resp = await client.post(
                f"{CLASSIFIER_URL}/classify",
                json={"text": text, "user_clearance": user_clearance},
            )
            return resp.json()
    except Exception as e:
        audit_log.append({
            "time": time.time(),
            "event": "classifier_error",
            "error": str(e),
        })
        return {"error": str(e)}


async def generate_response(query: str, context: str) -> str:
    """Generate LLM response via configured provider (fallback to echo)."""
    prompt = (
        f"Context:\n{context}\n\n"
        f"Question: {query}\n\n"
        f"Answer based only on the context above:"
    )
    try:
        if LLM_PROVIDER == "openai":
            return await _generate_openai(prompt)
        else:
            return await _generate_ollama(prompt)
    except Exception:
        return f"[LLM fallback] Based on context: {context[:300]}"


async def _generate_ollama(prompt: str) -> str:
    """Generate via Ollama /api/generate endpoint."""
    async with httpx.AsyncClient(timeout=30.0) as client:
        resp = await client.post(
            f"{LLM_URL}/api/generate",
            json={
                "model": LLM_MODEL,
                "prompt": prompt,
                "stream": False,
            },
        )
        result = resp.json()
        return result.get("response", "No response from LLM")


async def _generate_openai(prompt: str) -> str:
    """Generate via OpenAI-compatible /v1/chat/completions endpoint.

    Works with: OpenAI, Azure OpenAI, vLLM, LiteLLM, Ollama /v1, etc.
    """
    headers = {"Content-Type": "application/json"}
    if LLM_API_KEY:
        headers["Authorization"] = f"Bearer {LLM_API_KEY}"

    async with httpx.AsyncClient(timeout=30.0) as client:
        resp = await client.post(
            f"{LLM_URL}/v1/chat/completions",
            headers=headers,
            json={
                "model": LLM_MODEL,
                "messages": [
                    {"role": "system", "content": "Answer based only on the provided context."},
                    {"role": "user", "content": prompt},
                ],
                "temperature": 0.1,
            },
        )
        result = resp.json()
        return result["choices"][0]["message"]["content"]
