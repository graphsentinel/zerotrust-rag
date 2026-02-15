"""
Pluggable Vector Store Backends for ZeroTrustRAG.

Default: ChromaBackend (semantic search, cosine similarity, included in requirements)
Optional: InMemory (no deps), Pinecone, Weaviate, Milvus (install extras)

Usage:
    VECTOR_BACKEND=chroma      (default — semantic search via ChromaDB)
    VECTOR_BACKEND=inmemory    (keyword-based retrieval, no dependencies)
    VECTOR_BACKEND=pinecone    (requires: pip install pinecone-client)
    VECTOR_BACKEND=weaviate    (requires: pip install weaviate-client)
    VECTOR_BACKEND=milvus      (requires: pip install pymilvus)
"""

import re
from abc import ABC, abstractmethod


class VectorBackend(ABC):
    """Abstract interface for vector store backends."""

    @abstractmethod
    def add_documents(self, collection: str, documents: list[dict]) -> int:
        """Add documents to a collection. Returns count added."""
        ...

    @abstractmethod
    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        """Retrieve top_k relevant documents from a collection."""
        ...

    @abstractmethod
    def reset(self) -> None:
        """Clear all collections and documents."""
        ...

    @abstractmethod
    def collection_sizes(self) -> dict[str, int]:
        """Return {collection_name: doc_count} for all collections."""
        ...


# ─── InMemory Backend ────────────────────────────────────────────────────────


class InMemoryBackend(VectorBackend):
    """Keyword-based in-memory vector store. No external dependencies."""

    def __init__(self):
        self._store: dict[str, list[dict]] = {}

    def add_documents(self, collection: str, documents: list[dict]) -> int:
        if collection not in self._store:
            self._store[collection] = []
        base_idx = len(self._store[collection])
        for i, doc in enumerate(documents):
            entry = {
                "id": doc.get("id", f"{collection}-doc-{base_idx + i}"),
                "document": doc["document"],
                "metadata": doc.get("metadata", {}),
            }
            self._store[collection].append(entry)
        return len(documents)

    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        docs = self._store.get(collection, [])
        if not docs:
            return []
        query_words = set(re.findall(r"\w+", query_text.lower()))
        scored = []
        for doc in docs:
            doc_words = set(re.findall(r"\w+", doc["document"].lower()))
            overlap = len(query_words & doc_words)
            if overlap > 0:
                scored.append((overlap, doc))
        scored.sort(key=lambda x: x[0], reverse=True)
        if scored:
            return [s[1] for s in scored[:top_k]]
        return docs[:top_k]

    def reset(self) -> None:
        self._store.clear()

    def collection_sizes(self) -> dict[str, int]:
        return {k: len(v) for k, v in self._store.items()}


# ─── Chroma Backend ──────────────────────────────────────────────────────────


class ChromaBackend(VectorBackend):
    """ChromaDB backend — persistent or ephemeral vector store.

    Install: pip install chromadb
    Config env vars:
        CHROMA_HOST     (default: localhost)
        CHROMA_PORT     (default: 8000)
        CHROMA_PERSIST  (default: false — use ephemeral client)
    """

    def __init__(self, host: str = "localhost", port: int = 8000, persist: bool = False):
        import chromadb

        if persist:
            self._client = chromadb.HttpClient(host=host, port=port)
        else:
            self._client = chromadb.EphemeralClient()
        self._collections: dict[str, object] = {}

    def _get_collection(self, name: str):
        if name not in self._collections:
            self._collections[name] = self._client.get_or_create_collection(
                name=name,
                metadata={"hnsw:space": "cosine"},
            )
        return self._collections[name]

    def add_documents(self, collection: str, documents: list[dict]) -> int:
        col = self._get_collection(collection)
        # Use existing count as offset to avoid id collisions across ingests
        offset = col.count()
        ids = [doc.get("id", f"{collection}-{offset + i}") for i, doc in enumerate(documents)]
        texts = [doc["document"] for doc in documents]
        metadatas = [m or None for m in (doc.get("metadata") for doc in documents)]
        # Chroma rejects empty dicts — pass None to skip metadata
        if all(m is None or m == {} for m in metadatas):
            col.add(documents=texts, ids=ids)
        else:
            col.add(documents=texts, ids=ids, metadatas=[m or {"_": ""} for m in metadatas])
        return len(documents)

    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        col = self._get_collection(collection)
        results = col.query(query_texts=[query_text], n_results=top_k)
        docs = []
        for i, doc_text in enumerate(results["documents"][0]):
            docs.append({
                "id": results["ids"][0][i],
                "document": doc_text,
                "metadata": results["metadatas"][0][i] if results["metadatas"] else {},
            })
        return docs

    def reset(self) -> None:
        for name in list(self._collections.keys()):
            self._client.delete_collection(name)
        self._collections.clear()

    def collection_sizes(self) -> dict[str, int]:
        return {name: col.count() for name, col in self._collections.items()}


# ─── Pinecone Backend ────────────────────────────────────────────────────────


class PineconeBackend(VectorBackend):
    """Pinecone backend — managed vector database.

    Install: pip install pinecone-client
    Config env vars:
        PINECONE_API_KEY     (required)
        PINECONE_INDEX_NAME  (default: zerotrust-rag)
    """

    def __init__(self, api_key: str, index_name: str = "zerotrust-rag"):
        from pinecone import Pinecone

        self._pc = Pinecone(api_key=api_key)
        self._index = self._pc.Index(index_name)
        self._namespace_docs: dict[str, int] = {}

    def add_documents(self, collection: str, documents: list[dict]) -> int:
        vectors = []
        for i, doc in enumerate(documents):
            doc_id = doc.get("id", f"{collection}-{i}")
            # Pinecone requires dense vectors; use simple hash-based embedding
            text = doc["document"]
            embedding = self._text_to_vector(text)
            metadata = {**doc.get("metadata", {}), "document": text}
            vectors.append({"id": doc_id, "values": embedding, "metadata": metadata})
        self._index.upsert(vectors=vectors, namespace=collection)
        self._namespace_docs[collection] = (
            self._namespace_docs.get(collection, 0) + len(documents)
        )
        return len(documents)

    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        embedding = self._text_to_vector(query_text)
        results = self._index.query(
            vector=embedding, top_k=top_k, namespace=collection, include_metadata=True
        )
        docs = []
        for match in results.get("matches", []):
            meta = match.get("metadata", {})
            docs.append({
                "id": match["id"],
                "document": meta.pop("document", ""),
                "metadata": meta,
            })
        return docs

    def reset(self) -> None:
        for ns in list(self._namespace_docs.keys()):
            self._index.delete(delete_all=True, namespace=ns)
        self._namespace_docs.clear()

    def collection_sizes(self) -> dict[str, int]:
        return dict(self._namespace_docs)

    @staticmethod
    def _text_to_vector(text: str, dim: int = 384) -> list[float]:
        """Simple deterministic text-to-vector for demo (not semantic)."""
        import hashlib

        h = hashlib.sha384(text.encode()).digest()
        return [b / 255.0 for b in h[:dim]]


# ─── Weaviate Backend ────────────────────────────────────────────────────────


class WeaviateBackend(VectorBackend):
    """Weaviate backend — open-source vector database.

    Install: pip install weaviate-client
    Config env vars:
        WEAVIATE_URL     (default: http://localhost:8080)
        WEAVIATE_API_KEY (optional)
    """

    def __init__(self, url: str = "http://localhost:8080", api_key: str | None = None):
        import weaviate

        if api_key:
            auth = weaviate.auth.AuthApiKey(api_key=api_key)
            self._client = weaviate.connect_to_custom(url=url, auth_credentials=auth)
        else:
            self._client = weaviate.connect_to_local()
        self._collections: set[str] = set()

    def _ensure_collection(self, name: str):
        if name not in self._collections:
            if not self._client.collections.exists(name):
                self._client.collections.create(name=name)
            self._collections.add(name)

    def add_documents(self, collection: str, documents: list[dict]) -> int:
        self._ensure_collection(collection)
        col = self._client.collections.get(collection)
        with col.batch.dynamic() as batch:
            for doc in documents:
                batch.add_object(
                    properties={
                        "document": doc["document"],
                        "doc_id": doc.get("id", ""),
                        **doc.get("metadata", {}),
                    }
                )
        return len(documents)

    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        self._ensure_collection(collection)
        col = self._client.collections.get(collection)
        results = col.query.bm25(query=query_text, limit=top_k)
        docs = []
        for obj in results.objects:
            props = obj.properties
            docs.append({
                "id": props.get("doc_id", str(obj.uuid)),
                "document": props.get("document", ""),
                "metadata": {k: v for k, v in props.items() if k not in ("document", "doc_id")},
            })
        return docs

    def reset(self) -> None:
        for name in list(self._collections):
            self._client.collections.delete(name)
        self._collections.clear()

    def collection_sizes(self) -> dict[str, int]:
        sizes = {}
        for name in self._collections:
            col = self._client.collections.get(name)
            sizes[name] = col.aggregate.over_all(total_count=True).total_count
        return sizes


# ─── Milvus Backend ──────────────────────────────────────────────────────────


class MilvusBackend(VectorBackend):
    """Milvus backend — cloud-native vector database.

    Install: pip install pymilvus
    Config env vars:
        MILVUS_URI  (default: http://localhost:19530)
        MILVUS_TOKEN (optional)
    """

    def __init__(self, uri: str = "http://localhost:19530", token: str | None = None):
        from pymilvus import MilvusClient

        self._client = MilvusClient(uri=uri, token=token or "")
        self._collections: set[str] = set()

    def _ensure_collection(self, name: str):
        if name not in self._collections:
            if not self._client.has_collection(name):
                from pymilvus import CollectionSchema, DataType, FieldSchema

                fields = [
                    FieldSchema(name="id", dtype=DataType.VARCHAR, is_primary=True, max_length=256),
                    FieldSchema(name="document", dtype=DataType.VARCHAR, max_length=65535),
                    FieldSchema(name="embedding", dtype=DataType.FLOAT_VECTOR, dim=384),
                ]
                schema = CollectionSchema(fields=fields, enable_dynamic_field=True)
                self._client.create_collection(collection_name=name, schema=schema)
            self._collections.add(name)

    def add_documents(self, collection: str, documents: list[dict]) -> int:
        self._ensure_collection(collection)
        import hashlib

        data = []
        for doc in documents:
            text = doc["document"]
            h = hashlib.sha384(text.encode()).digest()
            embedding = [b / 255.0 for b in h[:384]]
            data.append({
                "id": doc.get("id", f"{collection}-{len(data)}"),
                "document": text,
                "embedding": embedding,
                **doc.get("metadata", {}),
            })
        self._client.insert(collection_name=collection, data=data)
        return len(documents)

    def query(self, collection: str, query_text: str, top_k: int = 3) -> list[dict]:
        self._ensure_collection(collection)
        import hashlib

        h = hashlib.sha384(query_text.encode()).digest()
        embedding = [b / 255.0 for b in h[:384]]
        results = self._client.search(
            collection_name=collection,
            data=[embedding],
            limit=top_k,
            output_fields=["document"],
        )
        docs = []
        for hit in results[0]:
            entity = hit.get("entity", {})
            docs.append({
                "id": hit.get("id", ""),
                "document": entity.get("document", ""),
                "metadata": {},
            })
        return docs

    def reset(self) -> None:
        for name in list(self._collections):
            self._client.drop_collection(name)
        self._collections.clear()

    def collection_sizes(self) -> dict[str, int]:
        sizes = {}
        for name in self._collections:
            stats = self._client.get_collection_stats(name)
            sizes[name] = stats.get("row_count", 0)
        return sizes


# ─── Factory ─────────────────────────────────────────────────────────────────


BACKENDS = {
    "inmemory": InMemoryBackend,
    "chroma": ChromaBackend,
    "pinecone": PineconeBackend,
    "weaviate": WeaviateBackend,
    "milvus": MilvusBackend,
}


def create_backend(backend_type: str = "chroma", **kwargs) -> VectorBackend:
    """Create a vector store backend by name.

    Args:
        backend_type: One of inmemory, chroma, pinecone, weaviate, milvus
        **kwargs: Backend-specific configuration

    Returns:
        Configured VectorBackend instance
    """
    cls = BACKENDS.get(backend_type.lower())
    if cls is None:
        raise ValueError(
            f"Unknown backend '{backend_type}'. Available: {', '.join(BACKENDS)}"
        )
    return cls(**kwargs)
