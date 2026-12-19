from pathlib import Path
import duckdb
import numpy as np
import torch
from sentence_transformers import SentenceTransformer

BASE_DIR = Path(__file__).resolve().parents[1]
DATA_DIR = BASE_DIR / "data"
CORPUS_PATH = DATA_DIR / "reviews_corpus.parquet"
EMBEDDINGS_PATH = DATA_DIR / "review_embeddings.npy"

# Free, compact multilingual model (384 dimensions) strong at Portuguese <-> English retrieval
MODEL_NAME = "intfloat/multilingual-e5-small"


def get_device() -> str:
    if torch.backends.mps.is_available():
        return "mps"  # Apple Silicon GPU acceleration
    return "cpu"


def load_reviews() -> list[dict]:
    """Load reviews sorted by order_id so row positions always match the saved .npy vectors."""
    if not CORPUS_PATH.exists():
        raise FileNotFoundError(
            f"Missing {CORPUS_PATH}. Run `python -m conversational_bi.src.build_review_corpus` first."
        )

    con = duckdb.connect(":memory:")
    cursor = con.execute(
        f"""
        SELECT
            order_id,
            order_status,
            is_delivered_order,
            is_delivered_late,
            delivery_delay_days,
            order_date,
            order_month,
            latest_review_score,
            customer_state,
            customer_region_name,
            macro_categories,
            product_categories,
            review_text
        FROM read_parquet('{CORPUS_PATH.as_posix()}')
        ORDER BY order_id
        """
    )
    cols = [desc[0] for desc in cursor.description]
    rows = [dict(zip(cols, r)) for r in cursor.fetchall()]
    con.close()
    return rows


def build_index(batch_size: int = 64) -> None:
    """Embed all Portuguese written reviews once and save vectors locally (zero API cost)."""
    rows = load_reviews()
    device = get_device()
    print(f"Loaded {len(rows):,} written reviews.")
    print(f"Loading embedding model '{MODEL_NAME}' on device='{device}' (first run downloads ~470 MB)...")

    model = SentenceTransformer(MODEL_NAME, device=device)
    model.max_seq_length = 256  # Olist comments are short; capping keeps speed high and RAM low

    # E5 convention: prefix stored documents with "passage: "
    passages = [f"passage: {r['review_text']}" for r in rows]

    embeddings = model.encode(
        passages,
        batch_size=batch_size,
        show_progress_bar=True,
        normalize_embeddings=True,  # Unit length -> cosine similarity becomes a simple dot product
        convert_to_numpy=True,
    )
    embeddings = np.asarray(embeddings, dtype=np.float32)

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    np.save(EMBEDDINGS_PATH, embeddings)
    size_mb = EMBEDDINGS_PATH.stat().st_size / (1024 * 1024)
    print(f"Saved embeddings to {EMBEDDINGS_PATH} ({embeddings.shape}, {size_mb:.1f} MB)")


class ReviewRetriever:
    """Hybrid metadata-filtered + semantic vector search over Olist reviews."""

    def __init__(self, device: str | None = None):
        if not EMBEDDINGS_PATH.exists():
            raise FileNotFoundError(
                f"Missing {EMBEDDINGS_PATH}. Run `python -m conversational_bi.src.review_rag` first."
            )
        self.rows = load_reviews()
        self.embeddings = np.load(EMBEDDINGS_PATH)
        if len(self.rows) != self.embeddings.shape[0]:
            raise ValueError(
                f"Index mismatch: {len(self.rows)} reviews vs {self.embeddings.shape[0]} vectors. "
                "Delete review_embeddings.npy and rebuild."
            )
        self.device = device or get_device()
        self._model: SentenceTransformer | None = None

    @property
    def model(self) -> SentenceTransformer:
        if self._model is None:
            self._model = SentenceTransformer(MODEL_NAME, device=self.device)
            self._model.max_seq_length = 256
        return self._model

    def search(
        self,
        query: str,
        top_k: int = 12,
        region: str | None = None,
        state: str | None = None,
        date_from: str | None = None,
        date_to: str | None = None,
        min_score: int | None = None,
        max_score: int | None = None,
        late_only: bool = False,
        non_delivered_only: bool = False,
        category: str | None = None,
    ) -> list[dict]:
        """Filter rows by exact Gold metadata first, then rank by cross-lingual similarity."""
        region_l = region.lower().strip() if region else None
        state_u = state.upper().strip() if state else None
        cat_l = category.lower().strip() if category else None

        valid_indices = []
        for idx, r in enumerate(self.rows):
            if region_l and (r["customer_region_name"] or "").lower() != region_l:
                continue
            if state_u and (r["customer_state"] or "").upper() != state_u:
                continue
            if date_from and (not r["order_date"] or r["order_date"] < date_from):
                continue
            if date_to and (not r["order_date"] or r["order_date"] > date_to):
                continue
            if min_score is not None and (
                r["latest_review_score"] is None or r["latest_review_score"] < min_score
            ):
                continue
            if max_score is not None and (
                r["latest_review_score"] is None or r["latest_review_score"] > max_score
            ):
                continue
            if late_only and r["is_delivered_late"] is not True:
                continue
            if non_delivered_only and r["is_delivered_order"] is not False:
                continue
            if cat_l:
                haystack = f"{r['macro_categories'] or ''} {r['product_categories'] or ''}".lower()
                if cat_l not in haystack:
                    continue
            valid_indices.append(idx)

        if not valid_indices:
            return []

        # E5 convention: prefix search queries with "query: "
        query_vec = self.model.encode(
            [f"query: {query}"],
            normalize_embeddings=True,
            convert_to_numpy=True,
        )[0].astype(np.float32)

        idx_arr = np.array(valid_indices, dtype=np.int64)
        scores = self.embeddings[idx_arr] @ query_vec
        k = min(top_k, len(valid_indices))
        top_local = np.argsort(scores)[::-1][:k]

        results = []
        for pos in top_local:
            row_copy = dict(self.rows[int(idx_arr[pos])])
            row_copy["similarity_score"] = round(float(scores[pos]), 4)
            results.append(row_copy)
        return results


if __name__ == "__main__":
    if not EMBEDDINGS_PATH.exists():
        build_index()

    print("\n--- Testing Cross-Lingual Search (English query -> Portuguese reviews) ---")
    retriever = ReviewRetriever()
    hits = retriever.search(
        query="product arrived damaged or broken in shipping",
        top_k=5,
        max_score=2,
    )
    for h in hits:
        print(
            f"  [sim={h['similarity_score']:.3f} | {h['latest_review_score']}* | "
            f"{h['order_date']} | {h['customer_region_name']}] {h['review_text'][:110]}"
        )
