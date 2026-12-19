import math
import re
import time
from google.genai import errors, types

RETRYABLE_CODES = {429, 500, 502, 503, 504}


def _extract_retry_delay(exc: Exception, default_sec: float) -> float:
    """Read Google's suggested 'retry in Xs' delay from 429 error messages."""
    match = re.search(r"retry in (\d+(?:\.\d+)?)s", str(exc), re.IGNORECASE)
    if match:
        return math.ceil(float(match.group(1))) + 2.0
    return default_sec


def call_gemini_with_retry(
    client,
    model: str,
    prompt: str,
    json_mode: bool = False,
    max_attempts: int = 5,
    base_delay: float = 2.0,
) -> str:
    """Call Gemini with rate-limit-aware backoff on 429/5xx API errors."""
    config = types.GenerateContentConfig(
        temperature=0.0,
        response_mime_type="application/json" if json_mode else None,
    )

    for attempt in range(1, max_attempts + 1):
        try:
            response = client.models.generate_content(
                model=model,
                contents=prompt,
                config=config,
            )
            return (response.text or "").strip()
        except errors.APIError as exc:
            if exc.code in RETRYABLE_CODES and attempt < max_attempts:
                if exc.code == 429:
                    wait_sec = _extract_retry_delay(exc, default_sec=22.0)
                else:
                    wait_sec = base_delay * (2 ** (attempt - 1))
                print(
                    f"  [API {exc.code}] Rate limit / busy—waiting {wait_sec:.0f}s "
                    f"({attempt}/{max_attempts - 1})..."
                )
                time.sleep(wait_sec)
                continue
            raise
