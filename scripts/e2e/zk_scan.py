#!/usr/bin/env python3
"""AC-ZK-01: zero-knowledge scan after a real Budget-A/B two-device sync.

Governing: specification/PRODUCT_BASELINE.md SB-SYNC-2 ("The server stores
only identity, membership, metadata, public keys, and opaque ciphertext") and
SB-SYNC-1; interface specification/openapi.yaml.

1. Runs the full two-device household + offline convergence journey of
   scripts/e2e/two_device_household.py (same devices.json registry, env
   overrides, AVD auto-create, 800 MB size guard with -wipe-data, adb reverse,
   visible emulator windows). Every phase receives synthetic canary values
   (input key "canary"): unusual amounts, and budget/account/category/payee/
   note/wish names carrying unique random tokens. The owner also makes a real
   local backup (recovery phrase recorded) and exports the household data key
   bytes from its keyring; the invitee exports its copy after convergence.
   Canaries are written to canaries.json in the run directory.
2. The emulators reach the backend through a host-side recording TCP relay
   (adb reverse device:18080 -> relay -> 127.0.0.1:18080), so the complete
   HTTP traffic of both apps is captured.
3. After convergence it collects: every table/column of the stand's Postgres
   (COPY per table, bytea decoded from hex, jsonb as text), a full pg_dump,
   the API and DB container logs since the run start, the captured HTTP
   traffic (de-chunked, gunzipped) and the device app sandboxes (vault,
   preferences, backups; harness output and code cache excluded).
4. Searches every source for every canary in plain, lowercase, UTF-8 and
   UTF-16LE forms, amounts as minor units / decimal / grouped / "CAD x", key
   bytes raw / hex / base64 / base64url, the native key-alias handles and the
   recovery phrase (full and 4-word windows). Every value is also examined in
   decoded views: base64/base64url and hex tokens (two levels), gzip and URL
   decoding.
5. Negative controls: a planted plaintext display name registered on the live
   stand must HIT in the DB and pg_dump scans, and synthetic planted values
   in every encoding/decoder path must HIT. PASS needs the journey to pass,
   zero canary hits in every gating source and every control to hit.

Raw dumps, logs and wire captures are scanned in memory/temporary files and
not retained (only sizes, digests, row counts and any hit excerpts).

Usage:
  scripts/e2e/zk_scan.py run [--keep-running]
  scripts/e2e/zk_scan.py selftest      # negative controls only (no devices)
"""

from __future__ import annotations

import argparse
import base64
import binascii
import csv
import datetime as dt
import gzip
import hashlib
import io
import json
import os
import re
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import two_device_household as thd  # noqa: E402

ROOT = thd.ROOT
PACKAGE = thd.PACKAGE
ENDPOINT = thd.ENDPOINT
API_CONTAINER = os.environ.get("E2E_ZK_API_CONTAINER", "symply-flutter-gate-nous6ikr-api-1")
DB_CONTAINER = os.environ.get("E2E_ZK_DB_CONTAINER", "symply-flutter-gate-nous6ikr-db-1")
# The Ionic stand must never be used for Flutter gates.
FORBIDDEN_CONTAINERS = {"api-api-1", "api-db-1"}
FORBIDDEN_PORTS = {8090, 8091}
DB_USER = "postgres"

GATING_SOURCES = ["server-db", "server-pgdump", "server-api-log", "server-db-log", "wire", "device-at-rest"]
INFO_SOURCES = ["device-logcat"]


class ZkError(RuntimeError):
    pass


# --------------------------------------------------------------- canaries --

_CONSONANTS = "bcdfghjkmnpqrstvwxz"


def token() -> str:
    """Letters outside a-f so no hex dump can produce it by chance."""
    return "".join(secrets.choice(_CONSONANTS) for _ in range(10))


def decimal(minor: int) -> str:
    return f"{minor // 100}.{minor % 100:02d}"


def grouped(minor: int) -> str:
    return f"{minor // 100:,}.{minor % 100:02d}"


def new_canaries() -> dict:
    t = {k: token() for k in (
        "budget", "inviteeBudget", "account", "category", "payee", "note",
        "wishTitle", "wishNotes", "offlineOwner", "offlineInvitee", "editOwner", "editInvitee",
    )}
    opening = secrets.randbelow(900_000_000) + 100_000_000  # 1,000,000.00 .. 9,999,999.99
    expense = secrets.randbelow(opening // 2 - 10_000_000) + 10_000_000  # >= 100,000.00
    wish = secrets.randbelow(90_000_000) + 10_000_000
    return {
        "tokens": t,
        "input": {
            "budgetName": f"Zk budget {t['budget']}",
            "inviteeBudgetName": f"Zk personal {t['inviteeBudget']}",
            "accountName": f"Zk account {t['account']}",
            "categoryName": f"Zk category {t['category']}",
            "payee": f"Zk payee {t['payee']}",
            "note": f"Zk note {t['note']} renovation deposit",
            "wishTitle": f"Zk wish {t['wishTitle']}",
            "wishNotes": f"Zk wish notes {t['wishNotes']}",
            "wishEstimate": decimal(wish),
            "offlinePayeeOwner": f"Zk offline {t['offlineOwner']}",
            "offlinePayeeInvitee": f"Zk offline {t['offlineInvitee']}",
            "editPayeeOwner": f"Zk edit {t['editOwner']}",
            "editPayeeInvitee": f"Zk edit {t['editInvitee']}",
            "openingAmount": decimal(opening),
            "expenseAmount": decimal(expense),
        },
        "amountsMinor": {"opening": opening, "expense": expense, "wishEstimate": wish},
    }


class Term:
    __slots__ = ("id", "kind", "needle", "binary", "group")

    def __init__(self, id_: str, kind: str, needle: bytes, *, binary: bool = False, group: str = "canary"):
        self.id = id_
        self.kind = kind
        self.needle = needle if binary else needle.lower()
        self.binary = binary
        self.group = group


def text_terms(id_: str, kind: str, value: str, group: str = "canary") -> list[Term]:
    out = [Term(f"{id_}:utf8", kind, value.encode("utf-8"), group=group)]
    out.append(Term(f"{id_}:utf16le", kind, value.encode("utf-16-le"), group=group))
    out.append(Term(f"{id_}:urlenc", kind, urllib.parse.quote(value).encode(), group=group))
    out.append(Term(f"{id_}:json-escaped", kind, json.dumps(value)[1:-1].encode(), group=group))
    return [term for i, term in enumerate(out) if term.needle not in [o.needle for o in out[:i]]]


def amount_terms(id_: str, minor: int, group: str = "canary") -> list[Term]:
    forms = {
        "minor": str(minor),
        "decimal": decimal(minor),
        "grouped": grouped(minor),
        "cad": f"CAD {decimal(minor)}",
    }
    return [Term(f"{id_}:{name}", "amount", value.encode(), group=group) for name, value in forms.items()]


def key_terms(id_: str, raw: bytes, group: str = "key") -> list[Term]:
    b64 = base64.b64encode(raw).decode()
    return [
        Term(f"{id_}:raw", "key", raw, binary=True, group=group),
        Term(f"{id_}:hex", "key", raw.hex().encode(), group=group),
        Term(f"{id_}:b64", "key", b64.rstrip("=").encode(), group=group),
        Term(f"{id_}:b64url", "key", base64.urlsafe_b64encode(raw).decode().rstrip("=").encode(), group=group),
    ]


def build_terms(canaries: dict, secrets_found: dict) -> list[Term]:
    terms: list[Term] = []
    for key, value in canaries["input"].items():
        if key.endswith("Amount") or key == "wishEstimate":
            continue
        terms += text_terms(f"text.{key}", "text", value)
    for key, value in canaries["tokens"].items():
        terms += text_terms(f"token.{key}", "token", value)
    for key, minor in canaries["amountsMinor"].items():
        terms += amount_terms(f"amount.{key}", minor)
    for i, (label, raw_b64) in enumerate(sorted(secrets_found.get("householdKeys", {}).items())):
        terms += key_terms(f"hdk.{label}", base64.b64decode(raw_b64))
    for role, aliases in sorted(secrets_found.get("keyAliases", {}).items()):
        for alias in aliases:
            suffix = alias.rsplit(".", 1)[-1] if alias.endswith((".agreement", ".signing")) else "prefix"
            terms += text_terms(f"alias.{role}.{suffix}", "key-handle", alias, group="key")
            if suffix == "prefix":
                # The per-account scope hash that names the Keystore entries.
                scope = alias.rsplit(".", 1)[-1]
                terms += text_terms(f"alias-scope.{role}", "key-handle", scope, group="key")
    phrase = secrets_found.get("recoveryPhrase")
    if phrase:
        terms += text_terms("phrase.full", "recovery-phrase", phrase, group="phrase")
        words = phrase.split()
        for i in range(len(words) - 3):
            terms.append(Term(f"phrase.window{i + 1}", "recovery-phrase", " ".join(words[i:i + 4]).encode(), group="phrase"))
    return terms


# --------------------------------------------------------------- decoders --

_B64 = re.compile(rb"[A-Za-z0-9+/_-]{16,}={0,2}")
_HEX = re.compile(rb"(?:\\x)?((?:[0-9a-fA-F]{2}){16,})")


def _b64decode(chunk: bytes) -> bytes | None:
    core = chunk.rstrip(b"=")
    padded = core + b"=" * (-len(core) % 4)
    try:
        if b"-" in core or b"_" in core:
            return base64.urlsafe_b64decode(padded)
        return base64.b64decode(padded, validate=True)
    except (binascii.Error, ValueError):
        return None


def views(data: bytes, depth: int = 0) -> list[tuple[str, bytes]]:
    """The value itself plus decoded views (base64/hex tokens, gzip, URL)."""
    out = [("plain", data)]
    if data[:2] == b"\x1f\x8b":
        try:
            out += [(f"gzip>{n}", v) for n, v in views(gzip.decompress(data), depth + 1)]
        except (OSError, EOFError):
            pass
    if depth >= 2:
        return out
    if b"%" in data or b"+" in data:
        unquoted = urllib.parse.unquote_to_bytes(data.replace(b"+", b" "))
        if unquoted != data:
            out.append(("url", unquoted))
    decoded: list[bytes] = []
    for match in _HEX.finditer(data):
        decoded.append(binascii.unhexlify(match.group(1)))
    for match in _B64.finditer(data):
        piece = _b64decode(match.group(0))
        if piece:
            decoded.append(piece)
    for blob in decoded:
        for name, view in views(blob, depth + 1):
            out.append((f"decoded{depth + 1}>{name}", view))
    return out


class Scanner:
    def __init__(self, terms: list[Term]):
        self.terms = terms
        self.hits: list[dict] = []
        self.items: dict[str, int] = {}
        self.bytes: dict[str, int] = {}

    def scan(self, source: str, where: str, data: bytes) -> int:
        self.items[source] = self.items.get(source, 0) + 1
        self.bytes[source] = self.bytes.get(source, 0) + len(data)
        found = 0
        seen: set[str] = set()
        for name, view in views(data):
            lowered = view.lower()
            for term in self.terms:
                if term.id in seen:
                    continue
                hay = view if term.binary else lowered
                at = hay.find(term.needle)
                if at < 0:
                    continue
                seen.add(term.id)
                found += 1
                start = max(0, at - 40)
                excerpt = view[start:at + len(term.needle) + 40]
                self.hits.append({
                    "source": source,
                    "where": where,
                    "view": name,
                    "term": term.id,
                    "kind": term.kind,
                    "group": term.group,
                    "excerpt": excerpt.decode("utf-8", "replace") if not term.binary else excerpt.hex(),
                })
        return found

    def count(self, source: str, *, groups: set[str] | None = None, exclude: set[str] | None = None) -> int:
        return sum(
            1 for h in self.hits
            if h["source"] == source
            and (groups is None or h["group"] in groups)
            and (exclude is None or h["group"] not in exclude)
        )


# ------------------------------------------------------------- recording --


class WireRelay:
    """Host TCP relay in front of the API; records both directions."""

    def __init__(self, upstream_port: int):
        self.upstream_port = upstream_port
        self.server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.server.bind(("127.0.0.1", 0))
        self.server.listen(64)
        self.port = self.server.getsockname()[1]
        self.connections: list[dict] = []
        self.lock = threading.Lock()
        self.closed = False
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self) -> None:
        while not self.closed:
            try:
                client, _ = self.server.accept()
            except OSError:
                return
            record = {"c2s": bytearray(), "s2c": bytearray(), "opened": time.time()}
            with self.lock:
                self.connections.append(record)
            try:
                upstream = socket.create_connection(("127.0.0.1", self.upstream_port), timeout=10)
                upstream.settimeout(None)
            except OSError:
                client.close()
                continue
            threading.Thread(target=self._pump, args=(client, upstream, record["c2s"]), daemon=True).start()
            threading.Thread(target=self._pump, args=(upstream, client, record["s2c"]), daemon=True).start()

    def _pump(self, src: socket.socket, dst: socket.socket, sink: bytearray) -> None:
        try:
            while True:
                data = src.recv(65536)
                if not data:
                    break
                with self.lock:
                    sink.extend(data)
                dst.sendall(data)
        except OSError:
            pass
        finally:
            for s in (src, dst):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def close(self) -> None:
        self.closed = True
        self.server.close()


def http_messages(stream: bytes) -> list[tuple[str, dict, bytes]]:
    """Split a raw HTTP/1.1 stream into (start line, headers, decoded body)."""
    out = []
    pos = 0
    while pos < len(stream):
        end = stream.find(b"\r\n\r\n", pos)
        if end < 0:
            out.append(("<trailing>", {}, stream[pos:]))
            break
        head = stream[pos:end].decode("latin-1").split("\r\n")
        headers = {}
        for line in head[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()
        pos = end + 4
        body = b""
        if headers.get("transfer-encoding", "").lower() == "chunked":
            chunks = []
            while pos < len(stream):
                line_end = stream.find(b"\r\n", pos)
                if line_end < 0:
                    break
                size = int(stream[pos:line_end].split(b";")[0] or b"0", 16)
                pos = line_end + 2
                if size == 0:
                    trailer = stream.find(b"\r\n", pos)
                    pos = (trailer + 2) if trailer >= 0 else len(stream)
                    break
                chunks.append(stream[pos:pos + size])
                pos += size + 2
            body = b"".join(chunks)
        elif "content-length" in headers:
            length = int(headers["content-length"])
            body = stream[pos:pos + length]
            pos += length
        if headers.get("content-encoding", "").lower() == "gzip" and body:
            try:
                body = gzip.decompress(body)
            except OSError:
                pass
        out.append((head[0], headers, body))
    return out


# ------------------------------------------------------------- collectors --


def sh(rec: thd.Recorder, argv: list[str], label: str, *, check: bool = True) -> subprocess.CompletedProcess:
    return rec.run(argv, label=label, check=check)


def capture(argv: list[str], *, timeout: float = 600) -> bytes:
    proc = subprocess.run(argv, capture_output=True, timeout=timeout)
    if proc.returncode != 0:
        raise ZkError(f"{' '.join(argv[:4])} failed ({proc.returncode}): {proc.stderr[-300:]!r}")
    return proc.stdout


def psql(sql: str, db: str = "symply") -> str:
    return capture(["docker", "exec", DB_CONTAINER, "psql", "-U", DB_USER, "-d", db, "-AtX", "-c", sql]).decode()


def scan_database(scanner: Scanner, evidence: dict) -> None:
    databases = [d for d in psql("select datname from pg_database where not datistemplate order by 1", "postgres").split() if d]
    tables_report = []
    for db in databases:
        rows = psql(
            "select table_schema, table_name from information_schema.tables "
            "where table_type='BASE TABLE' and table_schema not in ('pg_catalog','information_schema') order by 1,2",
            db,
        )
        for line in rows.splitlines():
            schema, table = line.split("|")
            columns = [
                tuple(c.split("|"))
                for c in psql(
                    "select column_name, data_type from information_schema.columns "
                    f"where table_schema='{schema}' and table_name='{table}' order by ordinal_position",
                    db,
                ).splitlines()
            ]
            raw = capture([
                "docker", "exec", DB_CONTAINER, "psql", "-U", DB_USER, "-d", db, "-X", "-c",
                f'COPY (SELECT * FROM "{schema}"."{table}") TO STDOUT WITH (FORMAT csv, HEADER true)',
            ])
            reader = csv.reader(io.StringIO(raw.decode("utf-8")))
            header = next(reader, [])
            types = dict(columns)
            count = 0
            for row_index, row in enumerate(reader):
                count += 1
                for name, cell in zip(header, row):
                    where = f"{db}.{schema}.{table}.{name}#{row_index}"
                    data = cell.encode("utf-8")
                    if types.get(name) == "bytea" and cell.startswith("\\x"):
                        data = binascii.unhexlify(cell[2:])
                    scanner.scan("server-db", where, data)
            tables_report.append({
                "db": db,
                "table": f"{schema}.{table}",
                "rows": count,
                "columns": [f"{n}:{t}" for n, t in columns],
                "csvBytes": len(raw),
            })
        dump = capture(["docker", "exec", DB_CONTAINER, "pg_dump", "-U", DB_USER, "--no-owner", db])
        scanner.scan("server-pgdump", f"pg_dump:{db}", dump)
        evidence.setdefault("pgDump", []).append({"db": db, "bytes": len(dump), "sha256": hashlib.sha256(dump).hexdigest()})
    evidence["tables"] = tables_report


def scan_logs(scanner: Scanner, since: str, evidence: dict) -> None:
    for source, container in (("server-api-log", API_CONTAINER), ("server-db-log", DB_CONTAINER)):
        proc = subprocess.run(["docker", "logs", "--since", since, container], capture_output=True, timeout=120)
        blob = proc.stdout + proc.stderr
        lines = blob.splitlines()
        scanner.scan(source, f"{container}:since-run-start", blob)
        evidence[source] = {"container": container, "since": since, "bytes": len(blob), "lines": len(lines), "sha256": hashlib.sha256(blob).hexdigest()}


def scan_wire(scanner: Scanner, relay: WireRelay, evidence: dict) -> None:
    requests: dict[str, int] = {}
    total = 0
    messages = 0
    with relay.lock:
        connections = [(bytes(c["c2s"]), bytes(c["s2c"])) for c in relay.connections]
    for n, (c2s, s2c) in enumerate(connections):
        total += len(c2s) + len(s2c)
        for direction, stream in (("c2s", c2s), ("s2c", s2c)):
            scanner.scan("wire", f"conn{n}.{direction}.raw", stream)
            for m, (start, headers, body) in enumerate(http_messages(stream)):
                messages += 1
                if direction == "c2s":
                    parts = start.split(" ")
                    if len(parts) >= 2:
                        path = re.sub(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", "{id}", parts[1].split("?")[0])
                        key = f"{parts[0]} {path}"
                        requests[key] = requests.get(key, 0) + 1
                scanner.scan("wire", f"conn{n}.{direction}.msg{m}.head", start.encode("latin-1") + b"\n" + "\n".join(f"{k}: {v}" for k, v in headers.items()).encode("latin-1"))
                if body:
                    scanner.scan("wire", f"conn{n}.{direction}.msg{m}.body", body)
    evidence["wire"] = {"connections": len(connections), "bytes": total, "httpMessages": messages, "requests": dict(sorted(requests.items()))}


def device_aliases(serial: str) -> list[str]:
    listing = subprocess.run(
        [thd.ADB, "-s", serial, "exec-out", "run-as", PACKAGE, "ls", "no_backup"],
        capture_output=True, text=True,
    ).stdout.split()
    prefixes = sorted({name[: -len(".committed")] for name in listing if name.endswith(".committed")})
    return [alias for prefix in prefixes for alias in (prefix, f"{prefix}.agreement", f"{prefix}.signing")]


DEVICE_DIRS = ["files", "shared_prefs", "databases", "no_backup", "app_flutter"]
# Harness, not app data: per-phase result files, and the debug kernel/snapshot
# that `flutter test` syncs (it embeds the SYMPLY_E2E_INPUT dart-define).
DEVICE_EXCLUDED = ("files/symply-e2e", "app_flutter/flutter_assets")


def scan_device(scanner: Scanner, role: str, serial: str, evidence: dict) -> None:
    script = (
        f"cd /data/data/{PACKAGE} && "
        f"tar -cf - --exclude=files/symply-e2e $(ls -d {' '.join(DEVICE_DIRS)} 2>/dev/null)"
    )
    remote = f"run-as {PACKAGE} sh -c {shlex.quote(script)}"
    proc = subprocess.run([thd.ADB, "-s", serial, "exec-out", remote], capture_output=True, timeout=300)
    files = []
    try:
        with tarfile.open(fileobj=io.BytesIO(proc.stdout)) as archive:
            for member in archive.getmembers():
                if not member.isfile():
                    continue
                if member.name.startswith(DEVICE_EXCLUDED):
                    continue
                data = archive.extractfile(member).read()
                files.append({"path": member.name, "bytes": len(data)})
                scanner.scan("device-at-rest", f"{role}:{member.name}", data)
    except tarfile.TarError as error:
        raise ZkError(f"device sandbox tar from {serial} failed: {error}; stderr {proc.stderr[-200:]!r}")
    if not files:
        raise ZkError(f"device sandbox of {serial} yielded no files")
    evidence.setdefault("deviceAtRest", {})[role] = {"files": files, "bytes": sum(f["bytes"] for f in files), "excluded": ["files/symply-e2e (harness results)", "app_flutter/flutter_assets (flutter test kernel with dart-defines)", "code_cache", "cache"]}
    logcat = subprocess.run([thd.ADB, "-s", serial, "logcat", "-d"], capture_output=True, timeout=120).stdout
    scanner.scan("device-logcat", f"{role}:logcat", logcat)
    evidence.setdefault("deviceLogcat", {})[role] = {"bytes": len(logcat)}


# ------------------------------------------------------- negative control --


def synthetic_controls(base_terms: list[Term]) -> dict:
    """Plant values in every encoding the scanner claims to see through."""
    planted = f"Zk control {token()}"
    planted_minor = secrets.randbelow(900_000_000) + 100_000_000
    planted_key = secrets.token_bytes(32)
    terms = (
        text_terms("control.text", "text", planted, group="control")
        + amount_terms("control.amount", planted_minor, group="control")
        + key_terms("control.key", planted_key, group="control")
    )
    scanner = Scanner(terms)
    body = json.dumps({"payee": planted, "amount": {"minor": planted_minor, "currency": "CAD"}}).encode()
    cases = {
        "plain": body,
        "uppercase": body.upper(),
        "bytea-raw": planted.encode() + b"\x00\x01",
        "base64-json": json.dumps({"payload": base64.b64encode(body).decode()}).encode(),
        "base64url-nested": base64.urlsafe_b64encode(json.dumps({"inner": base64.b64encode(body).decode()}).encode()).rstrip(b"="),
        "hex-bytea": b"\\x" + body.hex().encode(),
        "gzip": gzip.compress(body),
        "url-encoded": b"q=" + urllib.parse.quote_plus(planted).encode(),
        "utf16le": planted.encode("utf-16-le"),
        "decimal-amount": f"total={decimal(planted_minor)}".encode(),
        "key-raw": b"xx" + planted_key + b"yy",
        "key-hex": planted_key.hex().encode(),
        "key-b64": base64.b64encode(planted_key),
        "key-b64url": base64.urlsafe_b64encode(planted_key).rstrip(b"="),
    }
    chunk = body
    cases["http-chunked-gzip"] = b"".join([
        b"HTTP/1.1 200 OK\r\ncontent-encoding: gzip\r\ntransfer-encoding: chunked\r\n\r\n",
    ] + [f"{len(part):x}\r\n".encode() + part + b"\r\n" for part in (lambda g: [g[:7], g[7:]])(gzip.compress(chunk))] + [b"0\r\n\r\n"])
    results = {}
    for name, data in cases.items():
        if name == "http-chunked-gzip":
            found = 0
            for _, _, msg_body in http_messages(data):
                found += scanner.scan("control", name, msg_body)
        else:
            found = scanner.scan("control", name, data)
        results[name] = found
    # The real canary terms must not fire on the control corpus (no false
    # positives from the scanner itself).
    false_positive = Scanner(base_terms)
    for name, data in cases.items():
        false_positive.scan("control", name, data)
    return {
        "cases": results,
        "allHit": all(v > 0 for v in results.values()),
        "realTermsOnControlCorpus": len(false_positive.hits),
    }


def register_planted(run_dir: Path, evidence: dict) -> str:
    planted = f"Zk planted {token()}"
    body = json.dumps({
        "email": f"zk-control-{secrets.token_hex(4)}@example.test",
        "password": f"Zk-Control-88!{secrets.token_hex(6)}",  # Synthetic only.
        "displayName": planted,
    }).encode()
    request = urllib.request.Request(f"{ENDPOINT}/auth/register", data=body, headers={"content-type": "application/json"})
    # The shared stand throttles registration per address (429); back off.
    for attempt in range(12):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                status = response.status
        except urllib.error.HTTPError as error:
            status = error.code
        if status != 429:
            break
        time.sleep(10)
    evidence["plantedRegisterStatus"] = status
    if status != 201:
        raise ZkError(f"negative-control registration returned {status}")
    return planted


# -------------------------------------------------------------------- run --


def guard_stand() -> None:
    if thd.BACKEND_PORT in FORBIDDEN_PORTS or {API_CONTAINER, DB_CONTAINER} & FORBIDDEN_CONTAINERS:
        raise ZkError("Refusing the Ionic stand (api-api-1 / 8090).")
    mapping = capture(["docker", "port", API_CONTAINER, "8080/tcp"]).decode()
    if f":{thd.BACKEND_PORT}" not in mapping:
        raise ZkError(f"{API_CONTAINER} does not publish {thd.BACKEND_PORT}: {mapping!r}")
    capture(["docker", "exec", DB_CONTAINER, "pg_isready", "-U", DB_USER])


def new_run_id() -> str:
    return f"zk{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def git_state() -> tuple[str, bool]:
    head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    dirty = bool(subprocess.run(["git", "status", "--porcelain"], cwd=ROOT, capture_output=True, text=True).stdout.strip())
    return head, dirty


def command_run(args: argparse.Namespace) -> int:
    devices = thd.load_devices()
    thd.refuse_if_suite_running()
    guard_stand()
    if shutil.which("flutter") is None:
        raise ZkError("flutter is not on PATH.")
    status = thd.backend_alive()
    if status != 401:
        raise ZkError(f"Isolated backend {ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = thd.EVIDENCE_ROOT / f"flutter-zk-scan-{run_id}"
    run_dir.mkdir(parents=True)
    rec = thd.Recorder(run_dir)
    started = dt.datetime.now(dt.timezone.utc)
    head, dirty = git_state()
    canaries = new_canaries()
    (run_dir / "canaries.json").write_text(json.dumps({"synthetic": True, **canaries}, indent=2, sort_keys=True) + "\n")
    relay = WireRelay(thd.BACKEND_PORT)
    thd.HOST_PORT = relay.port
    journey = thd.Journey(run_id, run_dir, {"owner": devices["owner"], "invitee": devices["invitee"]}, rec)
    journey.extra_inputs = {"canary": canaries["input"]}
    summary = journey.summary
    summary.update({
        "acceptance": ["AC-ZK-01"],
        "journeyAcceptance": ["AC-HH-01", "AC-SYNC-01"],
        "startedAt": started.isoformat(),
        "git": head,
        "gitDirty": dirty,
        "containers": {"api": API_CONTAINER, "db": DB_CONTAINER},
        "wireRelayPort": relay.port,
        "canaries": "canaries.json",
        "limits": [
            "Android emulators, not physical devices.",
            "Device private keys live in Android Keystore and are not extractable; their handles (Keystore aliases and alias scope hashes) and the raw household data keys are searched instead.",
            "The local vault key in platform secure storage is not exported; the vault files themselves are scanned at rest.",
            "Raw dumps, logs and wire captures are scanned in memory and not retained; sizes, digests, row counts and hit excerpts are.",
            "The DB scan covers every row of the shared isolated stand, including earlier runs; canary tokens are unique to this run.",
        ],
    })
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}\nwire relay 127.0.0.1:{relay.port} -> {thd.BACKEND_PORT}")
    verdict = "FAIL"
    evidence: dict = {}
    found_secrets: dict = {"householdKeys": {}, "keyAliases": {}}
    exit_code = 1
    try:
        for role in ("owner", "invitee"):
            info = thd.boot(rec, devices[role], devices, run_dir)
            journey.serial[role] = info["serial"]
            summary["devices"][role] = info
        journey.save_summary()
        # Visible device windows: the emulators are started without
        # -no-window; bring them to the front for watching.
        subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of (every process whose name contains "qemu") to true'], capture_output=True)
        for role in ("owner", "invitee"):
            thd.set_online(rec, journey.serial[role], True)
            installed = rec.run(thd.adb(journey.serial[role], "shell", "pm", "path", PACKAGE), label=f"{role}-app-installed", check=False)
            if installed.returncode == 0 and "package:" in installed.stdout:
                rec.run(thd.adb(journey.serial[role], "shell", "pm", "clear", PACKAGE), label=f"{role}-app-clear")
                summary["devices"][role]["appDataCleared"] = True
            rec.run(thd.adb(journey.serial[role], "logcat", "-c"), label=f"{role}-logcat-clear", check=False)
        journey_error = None
        try:
            journey.run(offline=True)
            summary["journeyVerdict"] = "PASS"
        except (thd.JourneyError, subprocess.SubprocessError, OSError, KeyError) as error:
            summary["journeyVerdict"] = "FAIL"
            journey_error = str(error)
            summary["journeyFailure"] = journey_error
        journey.save_summary()

        # Secrets the app holds: household keys from both keyrings, the
        # recovery phrase, and both devices' native key aliases.
        for phase, result in journey.results.items():
            for epoch, raw in (result.get("out", {}).get("householdKeys") or {}).items():
                found_secrets["householdKeys"][f"{phase}.epoch{epoch}"] = raw
            if result.get("out", {}).get("recoveryPhrase"):
                found_secrets["recoveryPhrase"] = result["out"]["recoveryPhrase"]
        for role, serial in journey.serial.items():
            found_secrets["keyAliases"][role] = device_aliases(serial)
        (run_dir / "secrets-synthetic.json").write_text(json.dumps({"synthetic": True, **found_secrets}, indent=2, sort_keys=True) + "\n")
        terms = build_terms(canaries, found_secrets)
        scanner = Scanner(terms)
        evidence["termCount"] = len(terms)
        evidence["termKinds"] = sorted({t.kind for t in terms})

        for role, serial in journey.serial.items():
            scan_device(scanner, role, serial, evidence)
        relay_snapshot_time = time.time()
        scan_wire(scanner, relay, evidence)

        planted = register_planted(run_dir, evidence)
        planted_terms = text_terms("control.planted", "text", planted, group="control")
        scanner.terms = terms + planted_terms
        scan_database(scanner, evidence)
        since = (started - dt.timedelta(seconds=5)).strftime("%Y-%m-%dT%H:%M:%SZ")
        scan_logs(scanner, since, evidence)
        scanner.terms = terms

        household = journey.results.get("owner-setup", {}).get("out", {}).get("householdId")
        if household and re.fullmatch(r"[0-9a-f-]{36}", household):
            evidence["householdRows"] = {
                "householdId": household,
                "opMessages": int(psql(f"select count(*) from op_message where household_id='{household}'")),
                "keyEnvelopes": int(psql(f"select count(*) from key_envelope where household_id='{household}'")),
                "members": int(psql(f"select count(*) from membership where household_id='{household}'")),
            }

        controls = synthetic_controls(terms)
        live_control = {
            "plantedDisplayNameHits": {
                source: scanner.count(source, groups={"control"}) for source in ("server-db", "server-pgdump")
            },
        }
        live_control["hit"] = all(v > 0 for v in live_control["plantedDisplayNameHits"].values())
        summary["negativeControl"] = {"synthetic": controls, "live": live_control}

        hits = {source: scanner.count(source, exclude={"control"}) for source in GATING_SOURCES + INFO_SOURCES}
        summary["hits"] = hits
        summary["hitsByGroup"] = {
            source: {g: scanner.count(source, groups={g}) for g in ("canary", "key", "phrase")}
            for source in GATING_SOURCES + INFO_SOURCES
        }
        summary["scanned"] = {
            "items": scanner.items,
            "bytes": scanner.bytes,
            **evidence,
        }
        (run_dir / "hits.json").write_text(json.dumps([h for h in scanner.hits if h["group"] != "control"], indent=2) + "\n")
        (run_dir / "control-hits.json").write_text(json.dumps([h for h in scanner.hits if h["group"] == "control"], indent=2) + "\n")

        reasons = []
        if journey_error:
            reasons.append(f"journey: {journey_error}")
        if any(hits[s] for s in GATING_SOURCES):
            reasons.append("canary/key/phrase hits in gating sources")
        if not controls["allHit"] or controls["realTermsOnControlCorpus"]:
            reasons.append("synthetic negative control failed")
        if not live_control["hit"]:
            reasons.append("live negative control did not hit")
        if not found_secrets["householdKeys"] or not found_secrets.get("recoveryPhrase") or not all(found_secrets["keyAliases"].values()):
            reasons.append("key material / recovery phrase not obtained")
        rows = evidence.get("householdRows", {})
        if not rows.get("opMessages") or not rows.get("keyEnvelopes"):
            reasons.append("no ciphertext rows for the run household")
        if not evidence.get("wire", {}).get("bytes"):
            reasons.append("no wire traffic captured")
        summary["verdictReasons"] = reasons
        verdict = "PASS" if not reasons else "FAIL"
        summary["wireSnapshotAt"] = dt.datetime.fromtimestamp(relay_snapshot_time, dt.timezone.utc).isoformat()
        exit_code = 0 if verdict == "PASS" else 1
    except (ZkError, thd.JourneyError, subprocess.SubprocessError, OSError) as error:
        summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        summary["verdict"] = verdict
        for serial in journey.serial.values():
            try:
                thd.HOST_PORT = thd.BACKEND_PORT
                thd.set_online(rec, serial, True)
            except thd.JourneyError:
                pass
        relay.close()
        if not args.keep_running:
            summary["avdSizeMbAfterShutdown"] = thd.shutdown([devices["owner"], devices["invitee"]])
        summary["finishedAt"] = dt.datetime.now(dt.timezone.utc).isoformat()
        journey.save_summary()
        print(f"hits {summary.get('hits')}")
        print(f"verdict {verdict} -> {run_dir / 'summary.json'}")
    return exit_code


def command_selftest() -> int:
    canaries = new_canaries()
    terms = build_terms(canaries, {})
    result = synthetic_controls(terms)
    print(json.dumps(result, indent=2))
    return 0 if result["allHit"] and not result["realTermsOnControlCorpus"] else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--keep-running", action="store_true", help="Leave the emulators booted afterwards.")
    sub.add_parser("selftest")
    args = parser.parse_args()
    try:
        if args.command == "selftest":
            return command_selftest()
        return command_run(args)
    except (ZkError, thd.JourneyError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
