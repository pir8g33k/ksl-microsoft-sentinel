"""Imperva Cloud WAF SIEM logs -> Microsoft Sentinel (Logs Ingestion API). Path D worker logic.

Pure Python with no Azure Functions dependency, so it can be unit tested and reused
(for example from a Container Apps job). function_app.py wires it to a timer trigger.

Imperva log file layout (CEF, "Imperva API" delivery method):
    accountId:<n>\\nconfigId:<n>\\nchecksum:<md5>\\nformat:CEF\\nstartTime:..\\nendTime:..\\n
    [publicKeyId:<n>\\nkey:<base64>\\n]        only when log encryption is on
    |==|\\n
    <body>   zlib-compressed unless compression is off; AES-128-CBC encrypted when encryption is on

Encryption (same scheme as Imperva's incapsula-logs-downloader): the header's key: field is an
RSA (PKCS#1 v1.5) encrypted, base64 encoded AES key; the body is AES-CBC with a zero IV.
"""
from __future__ import annotations

import base64
import hashlib
import json
import logging
import re
import time
import zlib
from datetime import datetime, timezone
from typing import Callable, Iterable, Iterator, Optional

import requests

log = logging.getLogger("imperva_worker")

MAX_BATCH_BYTES = 900_000          # Logs Ingestion API limit: 1 MB per call
INDEX_ENTRY = re.compile(r"^\d+_(\d+)\.log$")
SEPARATOR = b"|==|\n"

# ---------------------------------------------------------------- Imperva log repository
class ImpervaClient:
    def __init__(self, log_server_url: str, api_id: str, api_key: str, timeout: int = 60,
                 session: Optional[requests.Session] = None):
        self.base = log_server_url.rstrip("/") + "/"
        self.auth = (api_id, api_key)
        self.timeout = timeout
        self.http = session or requests.Session()

    def fetch(self, name: str) -> bytes:
        r = self.http.get(self.base + name, auth=self.auth, timeout=self.timeout)
        r.raise_for_status()
        return r.content

    def index(self) -> list[str]:
        """Files listed in logs.index (Imperva keeps them for up to 48 hours), oldest first."""
        names = [l.strip() for l in self.fetch("logs.index").decode("utf-8").splitlines()]
        names = [n for n in names if INDEX_ENTRY.match(n)]
        return sorted(names, key=lambda n: int(INDEX_ENTRY.match(n).group(1)))


# ---------------------------------------------------------------- file decoding
def _header_fields(header: bytes) -> dict:
    out = {}
    for line in header.decode("utf-8", "replace").splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            out[k.strip()] = v.strip()
    return out


def _decrypt(body: bytes, enc_key_b64: str, private_key_pem: bytes) -> bytes:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    key = serialization.load_pem_private_key(private_key_pem, password=None)
    aes_key = base64.b64decode(key.decrypt(base64.b64decode(enc_key_b64), padding.PKCS1v15()))
    dec = Cipher(algorithms.AES(aes_key), modes.CBC(b"\x00" * 16)).decryptor()
    return dec.update(body) + dec.finalize()


def decode_file(raw: bytes, private_key_for: Callable[[str], Optional[bytes]] = lambda _id: None) -> str:
    """Returns the plain CEF text of one Imperva log file (header removed)."""
    parts = raw.split(SEPARATOR, 1)
    if len(parts) != 2:                      # no header: plain content
        return raw.decode("utf-8", "replace")
    fields, body = _header_fields(parts[0]), parts[1]

    enc_key = fields.get("key")
    if enc_key and enc_key != "-1":
        key_id = fields.get("publicKeyId", "")
        pem = private_key_for(key_id)
        if not pem:
            raise ValueError(f"log file is encrypted with public key {key_id!r} and no private key is configured "
                             "(set IMPERVA_PRIVATE_KEY or IMPERVA_PRIVATE_KEY_<id>, or turn encryption off in Imperva)")
        body = _decrypt(body, enc_key, pem)

    try:
        body = zlib.decompressobj().decompress(body)
    except zlib.error:
        pass                                  # compression is off

    checksum = fields.get("checksum")
    if checksum and hashlib.md5(body).hexdigest() != checksum:
        log.warning("checksum mismatch (header %s); processing the file anyway", checksum)
    return body.decode("utf-8", "replace")


def cef_lines(text: str) -> Iterator[str]:
    for line in text.splitlines():
        if line.startswith("CEF:"):
            yield line


# ---------------------------------------------------------------- CEF parsing
_FIELD = r"((?:[^|\\]|\\.)*)"                               # one header field, honours \| escapes
HEADER = re.compile(r"^CEF:(\d+)\|" + r"\|".join([_FIELD] * 6) + r"\|(.*)$")
KEY = re.compile(r"(?:^|(?<=\s))([A-Za-z0-9_.]+)=")


def parse_extension(ext: str) -> dict:
    out, keys = {}, list(KEY.finditer(ext))
    for i, k in enumerate(keys):
        end = keys[i + 1].start() if i + 1 < len(keys) else len(ext)
        out[k.group(1)] = ext[k.end():end].strip().replace("\\=", "=").replace("\\\\", "\\")
    return out


def _int(v) -> Optional[int]:
    return int(v) if isinstance(v, str) and v.isdigit() else None


def to_row(line: str) -> Optional[dict]:
    """One CEF line -> one row of ImpervaWAFPush_CL (stream Custom-ImpervaWAFPush)."""
    m = HEADER.match(line)
    if not m:
        return None
    e = parse_extension(m.group(8))
    start = _int(e.get("start"))
    ts = datetime.fromtimestamp(start / 1000, tz=timezone.utc) if start else datetime.now(timezone.utc)
    return {
        "TimeGenerated": ts.isoformat(),
        "DeviceVendor": m.group(2), "DeviceProduct": m.group(3),
        "SignatureId": m.group(5), "EventName": m.group(6), "Severity": m.group(7),
        "Action": e.get("act"), "SourceIP": e.get("src"), "SourcePort": _int(e.get("cpt")),
        "RequestURL": e.get("request"), "RequestMethod": e.get("requestMethod"),
        "QueryString": e.get("qstr"), "HttpStatus": _int(e.get("cn1")), "Protocol": e.get("app"),
        "UserAgent": e.get("requestClientApplication"), "ClientType": e.get("dproc"),
        "SiteName": e.get("sourceServiceName"), "SiteId": e.get("siteid"),
        "CountryCode": e.get("ccode"), "XForwardedFor": e.get("xff"),
        "PoP": e.get("deviceFacility"), "FileId": e.get("fileId"),
        "Extension": e,
    }


def batches(rows: Iterable[dict], max_bytes: int = MAX_BATCH_BYTES) -> Iterator[list]:
    batch, size = [], 2
    for row in rows:
        s = len(json.dumps(row, separators=(",", ":"))) + 1
        if batch and size + s > max_bytes:
            yield batch
            batch, size = [], 2
        batch.append(row)
        size += s
    if batch:
        yield batch


# ---------------------------------------------------------------- Sentinel (Logs Ingestion API)
class LogsIngestionClient:
    def __init__(self, tenant_id: str, client_id: str, client_secret: str, dce_uri: str,
                 dcr_immutable_id: str, stream: str, session: Optional[requests.Session] = None):
        self.token_url = f"https://login.microsoftonline.com/{tenant_id}/oauth2/v2.0/token"
        self.creds = {"client_id": client_id, "client_secret": client_secret,
                      "scope": "https://monitor.azure.com//.default", "grant_type": "client_credentials"}
        self.url = f"{dce_uri.rstrip('/')}/dataCollectionRules/{dcr_immutable_id}/streams/{stream}?api-version=2023-01-01"
        self.http = session or requests.Session()
        self._token, self._exp = None, 0.0

    def token(self) -> str:
        if self._token and time.time() < self._exp - 300:
            return self._token
        r = self.http.post(self.token_url, data=self.creds, timeout=30)
        r.raise_for_status()
        j = r.json()
        self._token, self._exp = j["access_token"], time.time() + int(j.get("expires_in", 3599))
        return self._token

    def send(self, batch: list) -> None:
        body = json.dumps(batch, separators=(",", ":"))
        for attempt in range(6):
            r = self.http.post(self.url, data=body, timeout=60, headers={
                "Authorization": f"Bearer {self.token()}", "Content-Type": "application/json"})
            if r.status_code == 401 and attempt == 0:
                self._token = None            # token revoked or expired early: get a new one once
                continue
            if r.status_code in (429, 500, 502, 503, 504):
                time.sleep(min(int(r.headers.get("Retry-After", 2 ** attempt)), 60))
                continue
            r.raise_for_status()
            return
        r.raise_for_status()
        raise RuntimeError(f"Logs Ingestion API kept failing: HTTP {r.status_code}")

    def push(self, rows: Iterable[dict]) -> int:
        n = 0
        for b in batches(rows):
            self.send(b)
            n += len(b)
        return n


# ---------------------------------------------------------------- one run
def run_once(imperva: ImpervaClient, sentinel: LogsIngestionClient, done: set,
             save_state: Callable[[set, list], None], max_seconds: int = 240,
             private_key_for: Callable[[str], Optional[bytes]] = lambda _id: None) -> dict:
    """Processes new files from logs.index until done or out of time. Returns run statistics."""
    started = time.time()
    listed = imperva.index()
    new = [f for f in listed if f not in done]
    stats = {"listed": len(listed), "new": len(new), "files": 0, "events": 0, "failed": []}
    for name in new:
        if time.time() - started > max_seconds:
            break
        try:
            text = decode_file(imperva.fetch(name), private_key_for)
            rows = [r for r in map(to_row, cef_lines(text)) if r]
            stats["events"] += sentinel.push(rows)
        except ValueError as e:               # undecryptable file: skip it, keep going, report it
            log.error("%s: %s", name, e)
            stats["failed"].append(name)
            continue
        done.add(name)
        save_state(done, listed)             # per file: a crash re-sends at most one file
        stats["files"] += 1
    return stats
