#!/usr/bin/env python3
"""Full-stack Ada4Microservices Compose E2E demo test suite.

Exercises two Ada4Microservices HTTP/2 servers (user-facing vault_api +
internal unexposed vault_enrichment), PostgreSQL 19 (SCRAM-SHA-256 +
PG_Data.Schema validation), Mailpit (real OTP email delivery), opaque
app_session_management sessions, HTTP2_Router.Pipeline.Runner 3-phase
pipelines with grant enforcement, unified DB -> h2c HTTP -> DB -> Respond
continuations under PG_POOL_SIZE=1 contention, rate limiting (429 + reset),
payload validation/edge cases, upstream fault paths, outer bookends + JSON
logs, and clean SIGTERM graceful drain.

Pure Python 3.10+ stdlib only.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path
from typing import Optional

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from test_pg19_e2e import (  # noqa: E402
    FLAG_END_STREAM,
    FRAME_DATA,
    H2CClient,
    H2Response,
    MAX_STREAM_ID,
    detect_engine,
    h2_get,
)

COMPOSE_FILE = SCRIPT_DIR / "compose.demo.yaml"
DEFAULT_PROJECT = "ada4m_demo_e2e"


class DemoComposeRunner:
    def __init__(self, engine: str, project: str, env: dict[str, str]) -> None:
        self.engine = engine
        self.project = project
        self.env = env

    def _run(
        self,
        args: list[str],
        check: bool = True,
        capture: bool = True,
        timeout: int = 120,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            args,
            cwd=str(SCRIPT_DIR),
            env=self.env,
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=capture,
            check=check,
            timeout=timeout,
        )

    def compose(
        self,
        *args: str,
        check: bool = True,
        capture: bool = True,
        timeout: int = 180,
    ) -> subprocess.CompletedProcess[str]:
        return self._run(
            [self.engine, "compose", "-p", self.project, "-f", str(COMPOSE_FILE), *args],
            check=check,
            capture=capture,
            timeout=timeout,
        )

    def engine_cmd(
        self,
        *args: str,
        check: bool = True,
        capture: bool = True,
        timeout: int = 60,
    ) -> subprocess.CompletedProcess[str]:
        return self._run([self.engine, *args], check=check, capture=capture, timeout=timeout)

    def container_id(self, service: str) -> str:
        res = self.engine_cmd(
            "ps", "-a", "-q",
            "--filter", f"label=com.docker.compose.project={self.project}",
            "--filter", f"label=com.docker.compose.service={service}",
        )
        lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
        assert lines, f"No container ID for service {service}"
        return lines[0]

    def logs(self, service: str) -> str:
        cid = self.container_id(service)
        res = self.engine_cmd("logs", cid, check=False)
        return res.stdout + "\n" + res.stderr

    def inspect(self, cid: str, fmt: str) -> str:
        return self.engine_cmd("inspect", "--format", fmt, cid).stdout.strip()

    def psql(self, sql: str, pg_user: str, pg_db: str) -> str:
        pg_pw = self.env.get("PGPASSWORD", "")
        res = self.compose(
            "exec", "-T", "-e", f"PGPASSWORD={pg_pw}", "postgres",
            "psql", "-U", pg_user, "-d", pg_db, "-t", "-A", "-c", sql,
            timeout=30,
        )
        return res.stdout.strip()


def h2_req(
    host: str,
    port: int,
    method: str,
    path: str,
    body: bytes = b"",
    headers: Optional[list[tuple[str, str]]] = None,
    timeout: float = 10.0,
) -> H2Response:
    hdrs = list(headers or [])
    if body:
        if not any(k.lower() == "content-length" for k, _ in hdrs):
            hdrs.append(("content-length", str(len(body))))
    with H2CClient(host, port, timeout=timeout) as cli:
        return cli.request(method, path, body=body, headers=hdrs, timeout=timeout)


def h2_json(
    host: str,
    port: int,
    method: str,
    path: str,
    payload: Optional[dict] = None,
    cookie: Optional[str] = None,
    xff: Optional[str] = None,
    extra_headers: Optional[list[tuple[str, str]]] = None,
    timeout: float = 10.0,
) -> H2Response:
    hdrs: list[tuple[str, str]] = []
    raw = b""
    if payload is not None:
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        hdrs.append(("content-type", "application/json"))
        hdrs.append(("content-length", str(len(raw))))
    if cookie is not None:
        hdrs.append(("cookie", cookie))
    if xff is not None:
        hdrs.append(("x-forwarded-for", xff))
    if extra_headers:
        hdrs.extend(extra_headers)
    with H2CClient(host, port, timeout=timeout) as cli:
        return cli.request(method, path, body=raw, headers=hdrs, timeout=timeout)


def wait_for_h2(host: str, port: int, timeout: float = 30.0) -> None:
    deadline = time.monotonic() + timeout
    last_err: Optional[Exception] = None
    while time.monotonic() < deadline:
        try:
            resp = h2_get(host, port, "/healthz", timeout=3.0)
            if resp.status == 200:
                return
        except Exception as exc:
            last_err = exc
        time.sleep(0.2)
    raise RuntimeError(f"Timed out waiting for h2c on {host}:{port}: {last_err}")


def wait_for_pg_healthy(runner: DemoComposeRunner, timeout: float = 45.0) -> str:
    pg_id = runner.container_id("postgres")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if runner.inspect(pg_id, "{{.State.Health.Status}}") == "healthy":
            return pg_id
        time.sleep(0.25)
    raise RuntimeError(
        "postgres did not become healthy:\n"
        + runner.compose("logs", "postgres", check=False).stdout
    )


def wait_for_readyz(host: str, port: int, timeout: float = 30.0) -> dict:
    deadline = time.monotonic() + timeout
    last_body = ""
    while time.monotonic() < deadline:
        try:
            resp = h2_get(host, port, "/readyz", timeout=3.0)
            last_body = resp.body.decode("utf-8", errors="replace")
            if resp.status == 200:
                data = json.loads(last_body)
                if data.get("status") == "ready" and data.get("pool_ready") and data.get("backend_ready"):
                    return data
        except Exception as exc:
            last_body = str(exc)
        time.sleep(0.2)
    raise RuntimeError(f"Timed out waiting for /readyz=200: {last_body}")


def mailpit_get(mailpit_port: int, path: str) -> dict:
    url = f"http://127.0.0.1:{mailpit_port}{path}"
    with urllib.request.urlopen(url, timeout=5.0) as resp:
        return json.loads(resp.read().decode("utf-8"))


def mailpit_fetch_latest_otp(mailpit_port: int, recipient: str, timeout: float = 10.0) -> str:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        data = mailpit_get(mailpit_port, "/api/v1/messages")
        for msg in data.get("messages", []):
            to_list = [t.get("Address", "").lower() for t in msg.get("To", [])]
            if recipient.lower() in to_list:
                detail = mailpit_get(mailpit_port, f"/api/v1/message/{msg['ID']}")
                text = detail.get("Text", "")
                m = re.search(r"\b(\d{6})\b", text)
                if m:
                    return m.group(1)
        time.sleep(0.2)
    raise RuntimeError(f"No OTP email found in Mailpit for {recipient}")


def mailpit_clear(mailpit_port: int) -> None:
    req = urllib.request.Request(
        f"http://127.0.0.1:{mailpit_port}/api/v1/messages",
        method="DELETE",
    )
    with urllib.request.urlopen(req, timeout=5.0):
        pass


def extract_cookie_pair(resp: H2Response, name: str = "ada4m_session") -> str:
    for k, v in resp.raw_headers:
        if k.lower() == "set-cookie":
            first = v.split(";", 1)[0].strip()
            if first.startswith(f"{name}="):
                return first
    raise AssertionError(f"Missing Set-Cookie for {name} in {resp.raw_headers}")


def login_via_otp(
    api_host: str,
    api_port: int,
    mailpit_port: int,
    email: str,
    xff: str,
) -> tuple[str, str]:
    """Requests OTP, fetches from Mailpit, verifies, and returns (cookie_pair, otp_code)."""
    mailpit_clear(mailpit_port)
    r1 = h2_json(api_host, api_port, "POST", "/api/auth/otp/request", {"email": email}, xff=xff)
    assert r1.status == 201, f"otp/request failed for {email}: {r1.status} {r1.body}"
    body1 = json.loads(r1.body)
    assert body1 == {"challenge_sent": True, "email": email}, f"unexpected otp/request body: {body1}"

    code = mailpit_fetch_latest_otp(mailpit_port, email)
    r2 = h2_json(
        api_host, api_port, "POST", "/api/auth/otp/verify",
        {"email": email, "code": code}, xff=xff,
    )
    assert r2.status == 200, f"otp/verify failed for {email}: {r2.status} {r2.body}"
    body2 = json.loads(r2.body)
    assert body2 == {"authenticated": True, "subject": email}, f"unexpected otp/verify body: {body2}"

    set_cookie_vals = [v for k, v in r2.raw_headers if k.lower() == "set-cookie"]
    assert len(set_cookie_vals) == 1, f"expected 1 set-cookie, got {set_cookie_vals}"
    assert "HttpOnly" in set_cookie_vals[0] and "SameSite=Lax" in set_cookie_vals[0], (
        f"missing security attributes in Set-Cookie: {set_cookie_vals[0]}"
    )
    return extract_cookie_pair(r2), code


def assert_can_refuse_new_conn(host: str, port: int, timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with H2CClient(host, port, timeout=1.5) as probe:
                probe.request("GET", "/healthz", timeout=1.5)
        except (ConnectionRefusedError, ConnectionResetError, EOFError, TimeoutError, OSError):
            return
        time.sleep(0.1)
    raise AssertionError(f"Server on {host}:{port} still accepts new h2c connections after SIGTERM")


def run_all_tests(args: argparse.Namespace) -> None:
    engine = detect_engine(args.engine)
    pg_user = "spark_demo"
    pg_pw = "spark_demo_scram_pw"
    pg_db = "ada4m_demo"
    api_host = "127.0.0.1"
    api_port = args.api_port
    mailpit_port = args.mailpit_port

    env = os.environ.copy()
    env.update({
        "PGUSER": pg_user,
        "PGPASSWORD": pg_pw,
        "PGDATABASE": pg_db,
        "PG_POOL_SIZE": str(args.pg_pool_size),
        "DEMO_API_PORT": str(api_port),
        "DEMO_MAILPIT_PORT": str(mailpit_port),
        "RATE_LIMIT_REQUESTS": "15",
        "RATE_LIMIT_WINDOW_SECONDS": "3",
        "SHUTDOWN_TIMEOUT_MS": "9000",
        "HTTP2_IDLE_TIMEOUT_MS": "15000",
    })

    runner = DemoComposeRunner(engine, args.project, env)

    print(f"[setup] engine={engine} project={args.project} api={api_host}:{api_port} mailpit={mailpit_port}")
    runner.compose("down", "-v", "--remove-orphans", check=False)

    try:
        # ------------------------------------------------------------------
        # PHASE 1: Pre-PG readiness, PG 19 SCRAM-SHA-256, schema validation,
        #          and outer bookend short-circuiting.
        # ------------------------------------------------------------------
        print("[phase 1] Building runtime image and starting servers BEFORE postgres:19 ...")
        runner.compose("build", "vault_api", "vault_enrichment")
        runner.compose("up", "-d", "--no-deps", "mailpit", "vault_enrichment", "vault_api")

        wait_for_h2(api_host, api_port)
        r_health = h2_get(api_host, api_port, "/healthz")
        assert r_health.status == 200 and json.loads(r_health.body)["status"] == "alive"

        r_ready_pre = h2_get(api_host, api_port, "/readyz")
        assert r_ready_pre.status == 503, f"expected 503 pre-PG, got {r_ready_pre.status} {r_ready_pre.body}"
        pre_body = json.loads(r_ready_pre.body)
        assert pre_body["pool_ready"] is False and pre_body["backend_ready"] is False
        print(f"  [ok] pre-PG /healthz=200, /readyz=503 ({pre_body})")

        print("[phase 1] Starting postgres:19 and waiting for readiness transition ...")
        runner.compose("up", "-d", "postgres")
        wait_for_pg_healthy(runner)
        ready_body = wait_for_readyz(api_host, api_port)
        assert ready_body["available_pool_slots"] == args.pg_pool_size, f"unexpected readyz: {ready_body}"

        pg_ver = runner.psql("SELECT version();", pg_user, pg_db)
        assert "PostgreSQL 19." in pg_ver, f"expected PG 19, got {pg_ver}"
        print(f"  [ok] PG ready: {pg_ver.split(',')[0]}; /readyz=200 ({ready_body})")

        # Validate SQL migrations via PG_Data.Schema.Schema_Batch_Validator
        r_schema = h2_json(api_host, api_port, "GET", "/api/schema/validate", xff="198.51.100.1")
        assert r_schema.status == 200, f"schema validation failed: {r_schema.status} {r_schema.body}"
        schema_data = json.loads(r_schema.body)
        assert schema_data == {"valid": True, "tables_validated": 3}, f"unexpected schema: {schema_data}"
        print(f"  [ok] PG_Data.Schema validated all 3 tables: {schema_data}")

        # Verify global outer bookend short-circuiting
        r_bookend = h2_json(api_host, api_port, "GET", "/api/blocked-by-bookend", xff="198.51.100.1")
        assert r_bookend.status == 403, f"expected 403 bookend block, got {r_bookend.status} {r_bookend.body}"
        assert json.loads(r_bookend.body).get("error") == "bookend_blocked"
        print("  [ok] outer bookend On_Request_Enter short-circuit verified (403 bookend_blocked)")

        # ------------------------------------------------------------------
        # PHASE 2: End-to-end OTP with Mailpit + negative OTP checks
        # ------------------------------------------------------------------
        print("[phase 2] Exercising one_time_code + Mailpit (lockout, replay, login) ...")
        mailpit_clear(mailpit_port)
        r_lock_req = h2_json(
            api_host, api_port, "POST", "/api/auth/otp/request",
            {"email": "lockout@example.com"}, xff="198.51.100.2",
        )
        assert r_lock_req.status == 201
        real_lock_code = mailpit_fetch_latest_otp(mailpit_port, "lockout@example.com")
        wrong_code = "000000" if real_lock_code != "000000" else "999999"

        for attempt in (1, 2):
            r_bad = h2_json(
                api_host, api_port, "POST", "/api/auth/otp/verify",
                {"email": "lockout@example.com", "code": wrong_code}, xff="198.51.100.2",
            )
            assert r_bad.status == 401 and json.loads(r_bad.body)["error"] == "otp_mismatch", (
                f"attempt {attempt}: expected otp_mismatch, got {r_bad.status} {r_bad.body}"
            )
        r_lock3 = h2_json(
            api_host, api_port, "POST", "/api/auth/otp/verify",
            {"email": "lockout@example.com", "code": wrong_code}, xff="198.51.100.2",
        )
        assert r_lock3.status == 401 and json.loads(r_lock3.body)["error"] == "otp_locked", (
            f"attempt 3: expected otp_locked, got {r_lock3.status} {r_lock3.body}"
        )
        # Real code must now fail because challenge is locked
        r_lock_real = h2_json(
            api_host, api_port, "POST", "/api/auth/otp/verify",
            {"email": "lockout@example.com", "code": real_lock_code}, xff="198.51.100.2",
        )
        assert r_lock_real.status == 401 and json.loads(r_lock_real.body)["error"] == "otp_locked"
        print("  [ok] OTP attempt lockout verified (2x otp_mismatch -> otp_locked -> real code rejected)")

        # Valid login + replay check for alice, readonly, admin
        alice_cookie, alice_otp = login_via_otp(
            api_host, api_port, mailpit_port, "alice@example.com", xff="198.51.100.3",
        )
        r_replay = h2_json(
            api_host, api_port, "POST", "/api/auth/otp/verify",
            {"email": "alice@example.com", "code": alice_otp}, xff="198.51.100.3",
        )
        assert r_replay.status == 401 and json.loads(r_replay.body)["error"] == "otp_consumed", (
            f"expected otp_consumed on replay, got {r_replay.status} {r_replay.body}"
        )

        readonly_cookie, _ = login_via_otp(
            api_host, api_port, mailpit_port, "readonly@example.com", xff="198.51.100.4",
        )
        admin_cookie, _ = login_via_otp(
            api_host, api_port, mailpit_port, "admin@example.com", xff="198.51.100.5",
        )
        print("  [ok] OTP login via Mailpit + Set-Cookie + single-use replay rejection verified")

        # ------------------------------------------------------------------
        # PHASE 3: Negative Auth (401/403), Expired & Revoked Sessions,
        #          3-Phase Pipeline, & Full DB -> HTTP(h2c) -> DB -> Respond
        # ------------------------------------------------------------------
        print("[phase 3] Testing auth (401/403), expired/revoked sessions, and 3-action chain ...")
        # Missing cookie -> 401 + www-authenticate
        r_unauth = h2_json(api_host, api_port, "GET", "/api/me", xff="198.51.100.6")
        assert r_unauth.status == 401 and "www-authenticate" in r_unauth.headers

        # Invalid cookie -> 401
        r_bad_tok = h2_json(
            api_host, api_port, "GET", "/api/me",
            cookie="ada4m_session=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            xff="198.51.100.6",
        )
        assert r_bad_tok.status == 401

        # Duplicate cookie -> 401
        r_dup_tok = h2_json(
            api_host, api_port, "GET", "/api/me",
            cookie=f"{alice_cookie}; {alice_cookie}",
            xff="198.51.100.6",
        )
        assert r_dup_tok.status == 401

        # Expired session -> 401
        exp_cookie, _ = login_via_otp(
            api_host, api_port, mailpit_port, "expired@example.com", xff="198.51.100.7",
        )
        r_exp_ok = h2_json(api_host, api_port, "GET", "/api/me", cookie=exp_cookie, xff="198.51.100.7")
        assert r_exp_ok.status == 200
        runner.psql(
            "UPDATE public.app_sessions SET expires_at = NOW() - INTERVAL '10 minutes' "
            "WHERE subject = 'expired@example.com';",
            pg_user, pg_db,
        )
        r_exp_401 = h2_json(api_host, api_port, "GET", "/api/me", cookie=exp_cookie, xff="198.51.100.7")
        assert r_exp_401.status == 401, f"expected 401 on expired session, got {r_exp_401.status}"

        # Revoked session (logout) -> 401
        rev_cookie, _ = login_via_otp(
            api_host, api_port, mailpit_port, "revoke@example.com", xff="198.51.100.8",
        )
        r_rev_ok = h2_json(api_host, api_port, "GET", "/api/me", cookie=rev_cookie, xff="198.51.100.8")
        assert r_rev_ok.status == 200
        r_logout = h2_json(api_host, api_port, "POST", "/api/auth/logout", cookie=rev_cookie, xff="198.51.100.8")
        assert r_logout.status == 200 and json.loads(r_logout.body)["revoked"] is True
        logout_sc = [v for k, v in r_logout.raw_headers if k.lower() == "set-cookie"]
        assert logout_sc and "Max-Age=0" in logout_sc[0]
        r_rev_401 = h2_json(api_host, api_port, "GET", "/api/me", cookie=rev_cookie, xff="198.51.100.8")
        assert r_rev_401.status == 401, f"expected 401 on revoked session, got {r_rev_401.status}"
        print("  [ok] 401 checks passed (missing, invalid, duplicate, expired, revoked)")

        # Grant / Role checks (403) + Request_Head.Query extraction
        r_ro_me = h2_json(
            api_host, api_port, "GET", "/api/me?source=e2e&verbose=1",
            cookie=readonly_cookie, xff="198.51.100.9",
        )
        ro_me_body = json.loads(r_ro_me.body)
        assert r_ro_me.status == 200 and ro_me_body["grant_count"] == 1
        assert ro_me_body["query"] == "source=e2e&verbose=1", (
            f"unexpected query field: {ro_me_body}"
        )
        r_ro_write = h2_json(
            api_host, api_port, "POST", "/api/items",
            {"title": "Forbidden write", "body": "Should fail"},
            cookie=readonly_cookie, xff="198.51.100.9",
        )
        assert r_ro_write.status == 403, f"expected 403 for readonly write, got {r_ro_write.status}"

        r_alice_admin = h2_json(
            api_host, api_port, "GET", "/api/admin/audit",
            cookie=alice_cookie, xff="198.51.100.9",
        )
        assert r_alice_admin.status == 403, f"expected 403 for alice admin, got {r_alice_admin.status}"

        # Full 3-phase pipeline + DB -> HTTP(h2c) -> DB -> Respond
        r_item = h2_json(
            api_host, api_port, "POST", "/api/items",
            {"title": "First Verified Item", "body": "Ada SPARK Gold rocks", "priority": 2},
            cookie=alice_cookie, xff="198.51.100.10",
        )
        assert r_item.status == 201, f"POST /api/items failed: {r_item.status} {r_item.body}"
        item_data = json.loads(r_item.body)
        assert item_data["owner"] == "alice@example.com"
        assert item_data["enriched_by"] == "vault_enrichment"
        assert item_data["enrichment_tag"] == "standard"
        assert item_data["word_count"] == 4
        assert item_data["before_auth_steps"] == 1
        assert item_data["during_auth_ran"] is True
        assert item_data["after_auth_steps"] == 1
        assert item_data["id"] >= 1

        r_admin_ok = h2_json(
            api_host, api_port, "GET", "/api/admin/audit",
            cookie=admin_cookie, xff="198.51.100.10",
        )
        assert r_admin_ok.status == 200
        audit_data = json.loads(r_admin_ok.body)
        assert audit_data["admin"] == "admin@example.com" and audit_data["total_items"] >= 1
        print(f"  [ok] 403 grant enforcement + 3-phase pipeline + DB->h2c->DB->Respond verified (id={item_data['id']})")

        # ------------------------------------------------------------------
        # PHASE 4: Payload Validation & Edge Cases
        # ------------------------------------------------------------------
        print("[phase 4] Testing invalid payloads (415/400/413) & edge cases (SQLi, UTF-8, empty) ...")
        # 415 wrong content type
        r_415 = h2_req(
            api_host, api_port, "POST", "/api/items",
            body=b'{"title":"x","body":"y"}',
            headers=[
                ("content-type", "text/plain"),
                ("cookie", alice_cookie),
                ("x-forwarded-for", "198.51.100.11"),
            ],
        )
        assert r_415.status == 415, f"expected 415, got {r_415.status} {r_415.body}"

        # 400 malformed JSON
        r_mal = h2_req(
            api_host, api_port, "POST", "/api/items",
            body=b'{"title": bad json',
            headers=[
                ("content-type", "application/json"),
                ("cookie", alice_cookie),
                ("x-forwarded-for", "198.51.100.11"),
            ],
        )
        assert r_mal.status == 400, f"expected 400 malformed JSON, got {r_mal.status}"

        # 400 schema / range errors
        for label, bad_payload in [
            ("missing_title", {"body": "no title"}),
            ("unknown_field", {"title": "ok", "body": "ok", "extra": 123}),
            ("empty_title", {"title": "", "body": "ok"}),
            ("priority_range", {"title": "ok", "body": "ok", "priority": 99}),
        ]:
            r_bad = h2_json(
                api_host, api_port, "POST", "/api/items", bad_payload,
                cookie=alice_cookie, xff="198.51.100.12",
            )
            assert r_bad.status == 400, f"{label}: expected 400, got {r_bad.status} {r_bad.body}"

        # 413 oversized payload (> 2048 bytes)
        huge_body = json.dumps({"title": "Big", "body": "A" * 2500}).encode("utf-8")
        r_413 = h2_req(
            api_host, api_port, "POST", "/api/items",
            body=huge_body,
            headers=[
                ("content-type", "application/json"),
                ("cookie", alice_cookie),
                ("x-forwarded-for", "198.51.100.12"),
            ],
        )
        assert r_413.status == 413, f"expected 413, got {r_413.status} {r_413.body}"

        # Valid edge cases: SQLi, UTF-8/emoji, empty body
        edge_cases = [
            ("sqli", "'; DROP TABLE vault_items; --", "1' OR '1'='1", "standard"),
            ("utf8", "Spark ✨ Café 日本語", "🚀 Formally verified!", "standard"),
            ("empty_body", "Empty body test", "", "empty-note"),
        ]
        for label, title, body_txt, exp_tag in edge_cases:
            r_edge = h2_json(
                api_host, api_port, "POST", "/api/items",
                {"title": title, "body": body_txt},
                cookie=alice_cookie, xff="198.51.100.13",
            )
            assert r_edge.status == 201, f"{label} failed: {r_edge.status} {r_edge.body}"
            ed = json.loads(r_edge.body)
            assert ed["title"] == title and ed["body"] == body_txt and ed["enrichment_tag"] == exp_tag
        print("  [ok] 415/400/413 negative checks + SQLi/UTF-8/empty edge cases verified")

        # ------------------------------------------------------------------
        # PHASE 5: PG_POOL_SIZE=1 Concurrency & Multiplexed HTTP/2 Contention
        # ------------------------------------------------------------------
        print(f"[phase 5] Stressing PG_POOL_SIZE={args.pg_pool_size} with concurrent & multiplexed h2c ...")
        n_conn = 10
        barrier = threading.Barrier(n_conn)
        errors: list[str] = []

        def worker(idx: int) -> None:
            try:
                ck = alice_cookie if idx % 2 == 0 else admin_cookie
                exp_owner = "alice@example.com" if idx % 2 == 0 else "admin@example.com"
                title = f"conn-item-{idx}"
                body_txt = f"payload for connection {idx}"
                barrier.wait(timeout=10.0)
                resp = h2_json(
                    api_host, api_port, "POST", "/api/items",
                    {"title": title, "body": body_txt},
                    cookie=ck, xff=f"198.51.101.{idx + 1}",
                    timeout=15.0,
                )
                if resp.status != 201:
                    errors.append(f"conn {idx}: status={resp.status} body={resp.body}")
                    return
                d = json.loads(resp.body)
                if d["owner"] != exp_owner or d["title"] != title or d["body"] != body_txt:
                    errors.append(f"conn {idx}: crosstalk! got {d}")
            except Exception as exc:
                errors.append(f"conn {idx}: {type(exc).__name__}: {exc}")

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(n_conn)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=20.0)
        assert not errors, f"Concurrent connection errors: {errors}"

        # Multiplexed 8 streams on a single HTTP/2 connection
        with H2CClient(api_host, api_port, timeout=15.0) as cli:
            max_streams = cli.peer_settings.get(3, 8)
            n_mux = min(8, max_streams)
            sids: list[tuple[int, str, str, str]] = []
            for i in range(n_mux):
                ck = alice_cookie if i % 2 == 0 else admin_cookie
                exp_owner = "alice@example.com" if i % 2 == 0 else "admin@example.com"
                title = f"mux-item-{i}"
                body_txt = f"multiplexed stream payload {i}"
                raw = json.dumps({"title": title, "body": body_txt}).encode("utf-8")
                sid = cli.send_request(
                    "POST", "/api/items", body=raw,
                    headers=[
                        ("content-type", "application/json"),
                        ("content-length", str(len(raw))),
                        ("cookie", ck),
                        ("x-forwarded-for", "198.51.102.1"),
                    ],
                )
                sids.append((sid, exp_owner, title, body_txt))
            for sid, exp_owner, title, body_txt in sids:
                resp = cli.wait_stream(sid, timeout=15.0)
                assert resp.status == 201, f"mux sid={sid}: status={resp.status} {resp.body}"
                d = json.loads(resp.body)
                assert d["owner"] == exp_owner and d["title"] == title and d["body"] == body_txt, (
                    f"mux crosstalk on sid={sid}: {d}"
                )

        post_ready = wait_for_readyz(api_host, api_port)
        assert post_ready["available_pool_slots"] == args.pg_pool_size
        print(f"  [ok] {n_conn}/{n_conn} concurrent conns + {n_mux}/{n_mux} multiplexed streams passed (0 crosstalk)")

        # ------------------------------------------------------------------
        # PHASE 6: Rate Limiting (429) & Window Recovery
        # ------------------------------------------------------------------
        print("[phase 6] Tripping rate limiter (429) and verifying window reset recovery ...")
        rl_xff = "198.51.100.77"
        tripped_resp: Optional[H2Response] = None
        with H2CClient(api_host, api_port, timeout=10.0) as rl_cli:
            for i in range(25):
                r = rl_cli.request(
                    "GET", "/api/schema/validate",
                    headers=[("x-forwarded-for", rl_xff)],
                )
                if r.status == 429:
                    tripped_resp = r
                    break
                assert r.status == 200, f"unexpected status before 429 at req {i}: {r.status}"
        assert tripped_resp is not None, "Rate limiter never tripped 429!"
        retry_after = int(tripped_resp.headers.get("retry-after", "0"))
        assert retry_after >= 1, f"missing/invalid retry-after header: {tripped_resp.headers}"
        print(f"  [ok] tripped 429 with retry-after={retry_after}s; waiting for window reset ...")
        time.sleep(retry_after + 0.6)
        r_recov = h2_json(api_host, api_port, "GET", "/api/schema/validate", xff=rl_xff)
        assert r_recov.status == 200, f"expected 200 after rate-limit reset, got {r_recov.status}"
        print("  [ok] rate limiter recovered cleanly to 200 after window reset")

        # ------------------------------------------------------------------
        # PHASE 7: Upstream Fault Paths (500 -> 502, unavailable -> 503)
        # ------------------------------------------------------------------
        print("[phase 7] Testing upstream error status (502) and temporary unavailability (503) ...")
        r_up_err = h2_json(
            api_host, api_port, "POST", "/api/items",
            {"title": "Trigger upstream error", "body": "boom", "simulate_upstream_error": True},
            cookie=alice_cookie, xff="198.51.100.20",
        )
        assert r_up_err.status == 502 and json.loads(r_up_err.body)["error"] == "upstream_error", (
            f"expected 502 upstream_error, got {r_up_err.status} {r_up_err.body}"
        )

        enr_cid = runner.container_id("vault_enrichment")
        runner.engine_cmd("stop", enr_cid)
        r_up_down = h2_json(
            api_host, api_port, "POST", "/api/items",
            {"title": "Upstream stopped", "body": "should 503"},
            cookie=alice_cookie, xff="198.51.100.20",
            timeout=10.0,
        )
        assert r_up_down.status == 503 and json.loads(r_up_down.body)["error"] == "upstream_unavailable", (
            f"expected 503 upstream_unavailable, got {r_up_down.status} {r_up_down.body}"
        )

        # Restarting vault_enrichment in Podman assigns a new IP; DNS cache
        # invalidation on connect failure must re-resolve and recover to 201!
        runner.engine_cmd("start", enr_cid)
        deadline = time.monotonic() + 10.0
        r_up_back = None
        while time.monotonic() < deadline:
            r_up_back = h2_json(
                api_host, api_port, "POST", "/api/items",
                {"title": "Upstream recovered", "body": "back online"},
                cookie=alice_cookie, xff="198.51.100.20",
            )
            if r_up_back.status == 201:
                break
            time.sleep(0.3)
        assert r_up_back is not None and r_up_back.status == 201, (
            f"expected 201 after upstream recovery, got {r_up_back.status if r_up_back else None}"
        )
        print("  [ok] upstream 502 error, 503 unavailability, and 201 recovery verified")

        # ------------------------------------------------------------------
        # PHASE 7B: v3 Roadmap — Path Params, Query Params, Multi-Statement
        #           DB Transactions (BEGIN/COMMIT/ROLLBACK), & h2c Reuse
        # ------------------------------------------------------------------
        print("[phase 7b] Testing v3 path/query params, DB transactions, and h2c reuse ...")
        rec_item = json.loads(r_up_back.body)
        rec_id = rec_item["id"]

        # 1. Path parameter extraction: GET /api/items/:id
        r_get_ok = h2_json(
            api_host, api_port, "GET", f"/api/items/{rec_id}",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_get_ok.status == 200, f"GET /api/items/:id expected 200, got {r_get_ok.status} {r_get_ok.body}"
        got_item = json.loads(r_get_ok.body)
        assert got_item["id"] == rec_id and got_item["title"] == "Upstream recovered"

        r_get_404 = h2_json(
            api_host, api_port, "GET", "/api/items/999999",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_get_404.status == 404, f"GET /api/items/999999 expected 404, got {r_get_404.status}"

        r_get_400 = h2_json(
            api_host, api_port, "GET", "/api/items/not-a-number",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_get_400.status == 400, f"GET /api/items/not-a-number expected 400, got {r_get_400.status}"

        # 2. Query parameter parsing: GET /api/items?min_risk=...&limit=...
        r_q_ok = h2_json(
            api_host, api_port, "GET", "/api/items?min_risk=0&limit=10",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_q_ok.status == 200, f"GET /api/items?min_risk=0&limit=10 expected 200, got {r_q_ok.status}"
        q_body = json.loads(r_q_ok.body)
        assert q_body["min_risk"] == 0 and q_body["limit"] == 10 and q_body["matching_count"] >= 1

        r_q_hi = h2_json(
            api_host, api_port, "GET", "/api/items?min_risk=999&limit=5",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_q_hi.status == 200 and json.loads(r_q_hi.body)["matching_count"] == 0

        r_q_bad = h2_json(
            api_host, api_port, "GET", "/api/items?limit=999",
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_q_bad.status == 400, f"GET /api/items?limit=999 expected 400, got {r_q_bad.status}"

        # 3. Multi-statement DB transaction: BEGIN -> INSERT 1 -> INSERT 2 -> COMMIT
        r_tx_ok = h2_json(
            api_host, api_port, "POST", "/api/items/batch",
            {"first_title": "tx-commit-1", "second_title": "tx-commit-2", "simulate_rollback": False},
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_tx_ok.status == 201, f"POST /api/items/batch commit expected 201, got {r_tx_ok.status} {r_tx_ok.body}"
        tx_ok = json.loads(r_tx_ok.body)
        assert tx_ok["committed"] is True and tx_ok["first_id"] > 0 and tx_ok["second_id"] > tx_ok["first_id"]
        for tid, expected_title in ((tx_ok["first_id"], "tx-commit-1"), (tx_ok["second_id"], "tx-commit-2")):
            r_chk = h2_json(
                api_host, api_port, "GET", f"/api/items/{tid}",
                cookie=alice_cookie, xff="198.51.100.25",
            )
            assert r_chk.status == 200 and json.loads(r_chk.body)["title"] == expected_title

        # 4. Multi-statement DB transaction: BEGIN -> INSERT 1 -> INSERT 2 -> ROLLBACK
        r_tx_rb = h2_json(
            api_host, api_port, "POST", "/api/items/batch",
            {"first_title": "tx-rb-1", "second_title": "tx-rb-2", "simulate_rollback": True},
            cookie=alice_cookie, xff="198.51.100.25",
        )
        assert r_tx_rb.status == 200, f"POST /api/items/batch rollback expected 200, got {r_tx_rb.status} {r_tx_rb.body}"
        tx_rb = json.loads(r_tx_rb.body)
        assert tx_rb["committed"] is False and tx_rb["first_id"] > 0 and tx_rb["second_id"] > tx_rb["first_id"]
        for tid in (tx_rb["first_id"], tx_rb["second_id"]):
            r_gone = h2_json(
                api_host, api_port, "GET", f"/api/items/{tid}",
                cookie=alice_cookie, xff="198.51.100.25",
            )
            assert r_gone.status == 404, f"Rolled-back item {tid} unexpectedly persisted!"

        # 5. Repeated outbound h2c calls reusing persistent multiplexed pool
        for idx in range(3):
            r_reuse = h2_json(
                api_host, api_port, "POST", "/api/items",
                {"title": f"h2c-reuse-{idx}", "body": "persistent h2c pool check"},
                cookie=alice_cookie, xff="198.51.100.26",
            )
            assert r_reuse.status == 201 and json.loads(r_reuse.body)["enriched_by"] == "vault_enrichment"

        # 6. W3C traceparent propagation across vault_api -> vault_enrichment (h2c)
        e2e_trace_id = "4bf92f3577b34da6a3ce929d0e0e4736"
        e2e_parent_span = "00f067aa0ba902b7"
        r_tp = h2_json(
            api_host, api_port, "POST", "/api/items",
            {"title": "traceparent-e2e", "body": "verify distributed trace propagation"},
            cookie=alice_cookie, xff="198.51.100.26",
            extra_headers=[("traceparent", f"00-{e2e_trace_id}-{e2e_parent_span}-01")],
        )
        assert r_tp.status == 201 and json.loads(r_tp.body)["enriched_by"] == "vault_enrichment"
        print("  [ok] path params, query params, BEGIN/COMMIT/ROLLBACK tx, h2c reuse, and traceparent verified")

        # ------------------------------------------------------------------
        # PHASE 8: Clean SIGTERM Graceful Drain + Structured JSON Logs Check
        # ------------------------------------------------------------------
        print("[phase 8] Testing SIGTERM graceful drain and inspecting JSON logs ...")
        api_cid = runner.container_id("vault_api")
        enr_cid = runner.container_id("vault_enrichment")

        with H2CClient(api_host, api_port, timeout=15.0) as cli:
            in_flight_body = json.dumps({
                "title": "In-flight SIGTERM item",
                "body": "must complete during graceful drain",
            }).encode("utf-8")
            sid1 = cli.send_request(
                "POST", "/api/items", body=b"",
                headers=[
                    ("content-type", "application/json"),
                    ("content-length", str(len(in_flight_body))),
                    ("cookie", alice_cookie),
                    ("x-forwarded-for", "198.51.100.30"),
                ],
                end_stream=False,
            )
            cli.ping_sync(b"DRAINCHK")

            runner.engine_cmd("kill", "--signal", "SIGTERM", api_cid)

            # Wait for Phase-1 GOAWAY(2^31-1, NO_ERROR)
            deadline = time.monotonic() + 5.0
            while not cli.goaways and time.monotonic() < deadline:
                cli.step()
            assert cli.goaways and cli.goaways[0] == (MAX_STREAM_ID, 0), (
                f"expected Phase-1 GOAWAY(2^31-1, 0), got {cli.goaways}"
            )

            assert_can_refuse_new_conn(api_host, api_port)

            # /readyz on existing connection must flip to 503 shutting_down=true
            sid_rdy = cli.send_request("GET", "/readyz")
            r_rdy_drain = cli.wait_stream(sid_rdy, timeout=5.0)
            assert r_rdy_drain.status == 503 and json.loads(r_rdy_drain.body)["shutting_down"] is True

            # Complete the in-flight POST /api/items across PG 19 + vault_enrichment
            cli.send_frame(FRAME_DATA, FLAG_END_STREAM, sid1, in_flight_body)
            r_inflight = cli.wait_stream(sid1, timeout=10.0)
            assert r_inflight.status == 201, f"in-flight drain failed: {r_inflight.status} {r_inflight.body}"

        # Wait for vault_api to exit cleanly with code 0
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline:
            if runner.inspect(api_cid, "{{.State.Running}}") == "false":
                break
            time.sleep(0.1)
        api_exit = runner.inspect(api_cid, "{{.State.ExitCode}}")
        assert api_exit == "0", f"vault_api exited with {api_exit}"

        # Graceful SIGTERM on vault_enrichment
        runner.engine_cmd("kill", "--signal", "SIGTERM", enr_cid)
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline:
            if runner.inspect(enr_cid, "{{.State.Running}}") == "false":
                break
            time.sleep(0.1)
        enr_exit = runner.inspect(enr_cid, "{{.State.ExitCode}}")
        assert enr_exit == "0", f"vault_enrichment exited with {enr_exit}"
        print("  [ok] both vault_api and vault_enrichment drained cleanly with exit code 0")

        # Verify structured JSON access logs & outer bookends on BOTH servers
        api_logs = runner.logs("vault_api")
        enr_logs = runner.logs("vault_enrichment")

        api_json_lines = [json.loads(ln) for ln in api_logs.splitlines() if ln.strip().startswith("{")]
        enr_json_lines = [json.loads(ln) for ln in enr_logs.splitlines() if ln.strip().startswith("{")]

        assert any(j.get("event") == "vault_bookend_enter" for j in api_json_lines), "missing vault_bookend_enter"
        assert any(j.get("event") == "vault_bookend_exit" and "short_circuited=true" in j.get("message", "")
                   for j in api_json_lines), "missing short_circuited=true bookend exit log"
        assert any("httpRequest" in j or "path" in j for j in api_json_lines), "missing vault_api access logs"

        assert any(j.get("event") == "enrichment_bookend_enter" for j in enr_json_lines), "missing enrichment_bookend_enter"
        assert any(j.get("event") == "enrichment_bookend_exit" for j in enr_json_lines), "missing enrichment_bookend_exit"
        assert any("httpRequest" in j or "path" in j for j in enr_json_lines), "missing vault_enrichment access logs"

        # Verify W3C traceparent correlation in structured JSON access logs
        api_access = [j for j in api_json_lines if "path" in j and "status" in j]
        enr_access = [j for j in enr_json_lines if "path" in j and "status" in j]
        assert api_access and enr_access
        for j in api_access + enr_access:
            tid = j.get("trace_id", "")
            sid = j.get("span_id", "")
            assert re.fullmatch(r"[0-9a-f]{32}", tid) and tid != "0" * 32, f"invalid trace_id in log: {j}"
            assert re.fullmatch(r"[0-9a-f]{16}", sid) and sid != "0" * 16, f"invalid span_id in log: {j}"
        assert any(
            j.get("trace_id") == e2e_trace_id and j.get("span_id") == e2e_parent_span
            for j in api_access
        ), f"vault_api did not log propagated traceparent {e2e_trace_id}"
        assert any(
            j.get("trace_id") == e2e_trace_id and j.get("span_id") != e2e_parent_span
            for j in enr_access
        ), f"vault_enrichment did not log propagated trace_id {e2e_trace_id} with fresh span_id"

        # Verify PostgreSQL 19 SCRAM-SHA-256 logs & zero unexpected FATALs
        pg_logs = runner.logs("postgres")
        marker = "PostgreSQL init process complete; ready for start up."
        post_init = pg_logs.split(marker, 1)[1] if marker in pg_logs else pg_logs
        fatals = [
            ln for ln in post_init.splitlines()
            if "FATAL:" in ln and "the database system is starting up" not in ln
        ]
        assert not fatals, f"Unexpected FATAL in postgres logs:\n" + "\n".join(fatals)
        assert "method=scram-sha-256" in post_init, "Missing scram-sha-256 auth in PG logs"
        print("  [ok] structured JSON access logs, outer bookend logs, and PG 19 SCRAM logs verified")

        print("\n=== ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED ===")
    finally:
        if not args.keep_up:
            print("[teardown] Running compose down -v --remove-orphans ...")
            runner.compose("down", "-v", "--remove-orphans", check=False)
            print("[teardown] Complete.")


def main() -> int:
    parser = argparse.ArgumentParser(description="Ada4Microservices full-stack Compose E2E demo test")
    parser.add_argument("--engine", choices=("podman", "docker"), default=None)
    parser.add_argument("--project", default=DEFAULT_PROJECT)
    parser.add_argument("--api-port", type=int, default=18090)
    parser.add_argument("--mailpit-port", type=int, default=18025)
    parser.add_argument("--pg-pool-size", type=int, default=1)
    parser.add_argument("--keep-up", action="store_true")
    args = parser.parse_args()
    run_all_tests(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
