"""Upload one file to S3-compatible object storage (Backblaze B2, Hetzner, AWS) with Signature V4.

Standard library only. The backup only ever writes: its key may be write-only, so this module has
no read, list or delete. Endpoint, bucket and key come from the deployment environment.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from datetime import UTC, datetime

from app.i18n import tr

SERVICE = "s3"


class S3Error(Exception):
    pass


def is_configured() -> bool:
    return all(
        os.environ.get(name, "").strip()
        for name in ("BACKUP_S3_ENDPOINT", "BACKUP_S3_BUCKET", "BACKUP_S3_KEY_ID", "BACKUP_S3_SECRET")
    )


def endpoint() -> urllib.parse.ParseResult:
    raw = os.environ.get("BACKUP_S3_ENDPOINT", "").strip().rstrip("/")
    if "://" not in raw:
        raw = "https://" + raw
    parsed = urllib.parse.urlparse(raw)
    if parsed.scheme != "https" and parsed.hostname not in ("localhost", "127.0.0.1"):
        raise S3Error(tr("Backup-Speicher muss per HTTPS erreichbar sein"))
    if not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.path not in ("", "/"):
        raise S3Error(tr("Ungültiger Backup-Endpoint"))
    return parsed


def region(host: str) -> str:
    """BACKUP_S3_REGION, else the region in a B2, Hetzner or AWS host name, else us-east-1."""
    explicit = os.environ.get("BACKUP_S3_REGION", "").strip()
    if explicit:
        return explicit
    for pattern in (
        r"^s3\.([a-z0-9-]+)\.backblazeb2\.com$",
        r"^([a-z0-9-]+)\.your-objectstorage\.com$",
        r"^s3[.-]([a-z0-9-]+)\.amazonaws\.com$",
    ):
        match = re.match(pattern, host)
        if match:
            return match.group(1)
    return "us-east-1"


def _hmac(key: bytes, text: str) -> bytes:
    return hmac.new(key, text.encode("utf-8"), hashlib.sha256).digest()


def signature(
    *,
    method: str,
    path: str,
    query: str,
    headers: dict[str, str],
    payload_hash: str,
    amz_date: str,
    region_name: str,
    key_id: str,
    secret: str,
    service: str = SERVICE,
) -> str:
    """The Authorization header of AWS Signature Version 4 for already encoded path and query."""
    names = sorted(name.lower() for name in headers)
    lowered = {name.lower(): " ".join(value.strip().split()) for name, value in headers.items()}
    canonical_headers = "".join(f"{name}:{lowered[name]}\n" for name in names)
    signed_headers = ";".join(names)
    canonical = "\n".join([method, path, query, canonical_headers, signed_headers, payload_hash])
    day = amz_date[:8]
    scope = f"{day}/{region_name}/{service}/aws4_request"
    to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = _hmac(_hmac(_hmac(_hmac(("AWS4" + secret).encode(), day), region_name), service), "aws4_request")
    signed = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    return f"AWS4-HMAC-SHA256 Credential={key_id}/{scope}, SignedHeaders={signed_headers}, Signature={signed}"


def put(key: str, data: bytes, content_type: str = "application/octet-stream", now: datetime | None = None) -> None:
    """Store `data` under BACKUP_S3_PREFIX + key (path style). Raises S3Error without echoing secrets."""
    if not is_configured():
        raise S3Error(tr("Backup-Speicher ist nicht eingerichtet"))
    base = endpoint()
    host = base.netloc
    bucket = os.environ["BACKUP_S3_BUCKET"].strip()
    prefix = os.environ.get("BACKUP_S3_PREFIX", "diabetes-assistant/").strip().lstrip("/")
    path = "/" + urllib.parse.quote(bucket, safe="") + "/" + urllib.parse.quote(prefix + key, safe="/-_.~")
    amz_date = (now or datetime.now(UTC)).strftime("%Y%m%dT%H%M%SZ")
    payload_hash = hashlib.sha256(data).hexdigest()
    headers = {
        "Host": host,
        "Content-Type": content_type,
        # Buckets with Object Lock refuse uploads without an integrity header.
        "Content-MD5": base64.b64encode(hashlib.md5(data).digest()).decode(),
        "x-amz-content-sha256": payload_hash,
        "x-amz-date": amz_date,
    }
    headers["Authorization"] = signature(
        method="PUT",
        path=path,
        query="",
        headers=headers,
        payload_hash=payload_hash,
        amz_date=amz_date,
        region_name=region(base.hostname or ""),
        key_id=os.environ["BACKUP_S3_KEY_ID"].strip(),
        secret=os.environ["BACKUP_S3_SECRET"].strip(),
    )
    request = urllib.request.Request(f"{base.scheme}://{host}{path}", data=data, headers=headers, method="PUT")
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            response.read()
    except urllib.error.HTTPError as error:
        # S3 explains a refusal in an XML <Code>; keep only that, never the request.
        with error:
            code = re.search(rb"<Code>([A-Za-z]+)</Code>", error.read() or b"")
        reason = code.group(1).decode() if code else ""
        raise S3Error(tr("Backup-Speicher lehnt ab ({status}) {reason}", status=error.code, reason=reason)) from None
    except (urllib.error.URLError, TimeoutError) as error:
        raise S3Error(tr("Backup-Speicher nicht erreichbar: {error}", error=type(error).__name__)) from None
