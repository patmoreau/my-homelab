#!/usr/bin/env python3
"""Tests for files/pipeline-stages.yaml: the level each real log format ends up with in Loki,
and that the Penpot MCP token never gets there.

Runs the pinned Promtail and Loki images locally, so it needs Docker (or a compatible CLI) but
no homelab access. Lines are shortened from the real container logs:
  ansible/roles/promtail/tests/test_log_levels.py
"""
import json
import pathlib
import re
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request

ROLES = pathlib.Path(__file__).resolve().parents[2]
E = "\x1b"
TOKEN = "s3cr3t.abc-_1"

# (container, logstream, expected level, line)
CASES = [
    # Serilog compact JSON: "@l" is omitted for Information.
    ("holefeeder_api", "stdout", "info", '{"@t":"2026-12-23T15:58:12.4Z","@mt":"Request finished {Method}","StatusCode":500}'),
    ("holefeeder_api", "stdout", "warn", '{"@t":"2026-12-23T14:42:44.0Z","@mt":"Overriding HTTP_PORTS","@l":"Warning"}'),
    ("holefeeder_api", "stdout", "error", '{"@t":"2026-12-23T14:42:45.0Z","@mt":"Unhandled","@l":"Error"}'),
    ("holefeeder_api", "stdout", "fatal", '{"@t":"2026-12-23T14:42:46.0Z","@mt":"Host died","@l":"Fatal"}'),
    ("holefeeder_api", "stdout", "debug", '{"@t":"2026-12-23T14:42:47.0Z","@mt":"Cache hit","@l":"Debug"}'),
    # Pino JSON.
    ("bookorbit-app", "stdout", "info", '{"level":30,"time":1798038900012,"pid":2,"msg":"User daily stats recomputed"}'),
    ("bookorbit-app", "stdout", "warn", '{"level":40,"time":1797882952927,"pid":2,"msg":"[HTTP] GET /api/v1/health"}'),
    ("bookorbit-app", "stdout", "error", '{"level":50,"time":1797882952928,"pid":2,"msg":"Job crashed"}'),
    # Access logs: the level follows the HTTP status.
    ("essere_app", "stdout", "info", '192.168.8.43 - - [23/Dec/2026:15:58:02 +0000] "GET / HTTP/1.1" 200 7171 "-" "Blackbox-Exporter/0.30.0" "-"'),
    ("holefeeder_web", "stdout", "warn", '192.168.8.40 - - [23/Dec/2026:15:43:01 +0000] "GET /nope HTTP/1.1" 404 582 "-" "curl/8" "10.88.0.1"'),
    ("penpot-frontend", "stdout", "error", '192.168.8.43 - - [23/Dec/2026:15:58:12 +0000] "GET / HTTP/1.1" 502 157 "-" "curl/8" us=- uct=- urt=- ua=-'),
    ("oauth2-proxy", "stdout", "info", '192.168.8.43 - e3ae176f - - [2026/12/23 15:58:02] 192.168.8.40:4180 GET - "/ping" HTTP/1.1 "Blackbox-Exporter/0.30.0" 200 2 0.000'),
    ("oauth2-proxy", "stdout", "error", '192.168.8.43 - e3ae1770 - - [2026/12/23 15:58:03] 192.168.8.40:4180 GET - "/x" HTTP/1.1 "curl/8" 500 2 0.000'),
    ("socket-proxy", "stdout", "info", '192.168.8.43:51348 [23/Dec/2026:15:58:12.550] dockerfrontend dockerbackend/dockersocket 0/0/0/0/0 200 339 - - ---- 1/1/0/0/0 0/0 "GET /_ping HTTP/1.1"'),
    ("socket-proxy", "stdout", "warn", '192.168.8.43:51349 [23/Dec/2026:15:58:13.550] dockerfrontend dockerfrontend/<NOSRV> 0/-1/-1/-1/0 403 192 - - PR-- 1/1/0/0/0 0/0 "POST /x HTTP/1.1"'),
    ("essere_directus", "stdout", "info", "[15:58:09] GET /admin 200 0ms"),
    ("essere_directus", "stdout", "error", "[15:58:10] GET /server/health 503 237ms"),
    ("filestash", "stdout", "info", "2026/12/23 10:58:05 HTTP 200 GET 0.3ms /"),
    ("filestash", "stdout", "warn", "2026/12/23 10:58:06 HTTP 404 GET 0.3ms /x"),
    # Penpot's nginx cannot change its error log format, so Promtail redacts the token.
    ("penpot-frontend", "stderr", "error", f'2026/12/23 15:56:07 [error] 9#9: *1 connect() failed, request: "POST /mcp/stream?userToken={TOKEN} HTTP/1.1", upstream: "http://127.0.0.1:4401/mcp?userToken={TOKEN}", host: "x"'),
    # A level word after an optional timestamp, with or without brackets and colours.
    ("karakeep", "stdout", "info", f"2026-12-23T15:58:12.521Z {E}[32minfo{E}[39m: --> GET /api/health {E}[32m200{E}[0m 0ms"),
    ("karakeep", "stdout", "error", f"2026-12-19T15:17:31.567Z {E}[31merror{E}[39m: [Crawler][6] Crawling job failed"),
    ("seerr", "stdout", "info", f"2026-12-23T15:55:16.163Z [{E}[32minfo{E}[39m][Jellyfin Sync]: Scan Complete"),
    ("seerr", "stdout", "error", f"2026-12-21T23:12:23.887Z [{E}[31merror{E}[39m][Auth]: Failed to delete device"),
    ("homepage", "stdout", "error", f"[2026-12-23T15:44:47.099Z] {E}[31merror{E}[39m: <qnapProxyHandler> rejected"),
    ("essere_directus", "stdout", "warn", "[06:52:20.335] WARN: Couldn't find webhook or manual triggered flow"),
    ("jellyfin", "stdout", "info", "[09:35:07] [INF] [46] Emby.Server.WebSocketManager: WS request"),
    ("jellyfin", "stdout", "warn", "[09:35:05] [WRN] [44] Emby.Server.WebSocketConnection: error receiving data"),
    ("jellyfin", "stdout", "error", "[09:35:06] [ERR] [44] Emby.Server.Main: boom"),
    ("penpot-exporter", "stdout", "info", 'INF 15:55:34.6350 [app.wasm.pool] hint="render worker exited", code=1'),
    ("penpot-backend", "stdout", "info", '[2026-12-23 00:00:02.981] I app.storage.pending-gc - hint="task finished", total=0'),
    ("penpot-backend", "stdout", "error", '[2026-12-23 00:00:03.981] E app.http.errors - hint="internal error"'),
    ("penpot-mcp", "stdout", "info", f"{E}[32mINFO{E}[39m [2026-12-23 15:56:07.782] (PenpotMcpServer): Received MCP request"),
    ("pocket-id", "stdout", "info", "Dec 23 10:46:52 INF Cron job run completed cronJob=DeleteUnverifiedSignups"),
    ("cloudflared", "stderr", "info", "2026-12-23T10:13:50Z INF Registered tunnel connection connIndex=0"),
    ("traefik", "stdout", "error", f"{E}[90m2026-12-23T14:24:16Z{E}[0m {E}[31mERR{E}[0m {E}[1mError calling oauth2/auth{E}[0m"),
    ("holefeeder_web", "stderr", "info", "2026/12/23 14:42:46 [notice] 1#1: start worker process 27"),
    ("essere_app", "stderr", "error", '2026/12/23 07:18:49 [error] 2#2: *75755 open() "/x.js.map" failed (2: No such file)'),
    # Formats of their own.
    ("immich_server", "stdout", "info", f"{E}[32m[Nest] 2  - {E}[39m12/23/2026, 3:30:00 PM {E}[32m    LOG{E}[39m {E}[33m[Microservices:VersionService]{E}[39m Found v4.0.1"),
    ("immich_server", "stdout", "error", f"{E}[31m[Nest] 2  - {E}[39m12/23/2026, 12:00:00 AM {E}[31m  ERROR{E}[39m {E}[33m[Microservices:{{}}]{E}[39m Unable to run job handler"),
    ("holefeeder_postgres", "stderr", "info", "2026-12-23 15:55:15.965 UTC [27] LOG:  checkpoint complete: wrote 10 buffers"),
    ("essere_postgres", "stderr", "error", "2026-12-23 12:57:59.564 UTC [58425] ERROR:  duplicate key value violates unique constraint"),
    ("essere_postgres", "stderr", "info", "2026-12-23 12:57:59.565 UTC [58425] DETAIL:  Key (session_id)=(7059a80b) already exists."),
    ("immich_redis", "stdout", "info", "2:M 23 Dec 2026 15:53:59.161 * Background saving terminated with success"),
    ("penpot-valkey", "stdout", "warn", "2:M 19 Dec 2026 19:16:28.293 # WARNING Memory overcommit must be enabled!"),
    ("cadvisor", "stderr", "error", "E1223 15:57:53.494834       1 info.go:113] Failed to get system UUID"),
    ("cadvisor", "stderr", "info", "I1223 15:57:53.494835       1 manager.go:1] Starting recovery"),
    ("karakeep-chrome", "stderr", "info", "[1223/155027.701084:INFO:config_dir_policy_loader.cc(118)] Skipping platform policies"),
    # service-watcher writes failures with console.error, everything else with console.log.
    ("service-watcher", "stdout", "info", "2026-12-23T15:57:47.537Z - Checking QNAP status..."),
    ("service-watcher", "stderr", "error", "Renovate poll failed: 403 from /search/issues"),
    # Without a level of its own, Loki's detection still decides.
    ("mealie", "stdout", "unknown", "plain text without any marker"),
    ("radarr", "stdout", "info", "[Info] RssSyncService: Starting RSS Sync"),
]


def sh(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def image(role):
    unit = (ROLES / role / "templates" / f"{role}.container").read_text()
    return re.search(r"^Image=(\S+)", unit, re.M).group(1)


def indent(text, by):
    return "".join(" " * by + line for line in text.splitlines(keepends=True))


def config(cases):
    jobs = "".join(
        f"      - targets: [localhost]\n"
        f"        labels: {{container: {c}, logstream: {s}, __path__: /t/{i}.log}}\n"
        for i, (c, s, _, _) in enumerate(cases)
    )
    stages = (ROLES / "promtail/files/pipeline-stages.yaml").read_text()
    return (
        "server: {http_listen_port: 9080, grpc_listen_port: 0}\n"
        "positions: {filename: /tmp/positions.yaml}\n"
        "clients: [{url: 'http://127.0.0.1:3100/loki/api/v1/push'}]\n"
        "scrape_configs:\n  - job_name: test\n    static_configs:\n"
        + jobs + "    pipeline_stages:\n" + indent(stages, 6)
    )


def levels(port):
    query = urllib.parse.urlencode({"query": '{container=~".+"}', "limit": 5000, "since": "1h"})
    url = f"http://127.0.0.1:{port}/loki/api/v1/query_range?{query}"
    found = {}
    for stream in json.load(urllib.request.urlopen(url, timeout=5))["data"]["result"]:
        for _, line in stream["values"]:
            found[(stream["stream"]["container"], line)] = stream["stream"].get("detected_level")
    return found


def main():
    ids = []
    with tempfile.TemporaryDirectory(dir=pathlib.Path.home()) as tmp:
        work = pathlib.Path(tmp)
        for i, case in enumerate(CASES):
            (work / f"{i}.log").write_text(case[3] + "\n")
        (work / "promtail.yaml").write_text(config(CASES))
        try:
            loki_config = ROLES / "loki/config/loki-config.yaml"
            loki = sh("docker", "run", "-d", "-p", "127.0.0.1::3100",
                      "-v", f"{loki_config}:/etc/loki/local-config.yaml:ro", image("loki"),
                      "-config.file=/etc/loki/local-config.yaml")
            ids.append(loki)
            port = sh("docker", "port", loki, "3100/tcp").split(":")[-1]
            promtail = sh("docker", "run", "-d", "--network", f"container:{loki}",
                          "-v", f"{work}:/t:ro", image("promtail"), "-config.file=/t/promtail.yaml")
            ids.append(promtail)
            found, deadline = {}, time.time() + 90
            while len(found) < len(CASES) and time.time() < deadline:
                time.sleep(2)
                try:
                    found = levels(port)
                except OSError:
                    pass
            if not found:
                print(subprocess.run(["docker", "logs", "--tail", "20", promtail],
                                     capture_output=True, text=True).stderr)
        finally:
            for container in reversed(ids):
                sh("docker", "rm", "-f", container)
    failed = 0
    for container, _, expected, line in CASES:
        got = found.get((container, line.replace(TOKEN, "<redacted>")), "<line never arrived>")
        if got != expected:
            failed += 1
            print(f"FAIL {container}: expected {expected!r}, got {got!r}: {line[:90]!r}")
    print(f"{len(CASES) - failed}/{len(CASES)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
