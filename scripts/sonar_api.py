#!/usr/bin/env python3
"""sonar_api.py — read the weyland SonarQube API from rogueone (2026-10-02).

    sonar_api.py gate [projectKey]          # why the quality gate passed/failed: conditions + new-code issues + hotspots
    sonar_api.py review-safe <file> <reason> # mark that file's new-code hotspots REVIEWED/SAFE, reason as comment
    sonar_api.py precheck <file> [file ...]  # scan files in a throwaway project BEFORE handoff (the CI gate's rules)
    sonar_api.py <api-path> [key=value ...]  # any GET, raw JSON — e.g. rules/search activation=true languages=py,java

Reaches Sonar through the LAN NodePort `sonarqube-api-lan` (mother.weyland.lab:30969 -> sonarqube:9000) as `admin`, with
the password from SONAR_ADMIN_PW in the gitignored scripts/.env — load it first, never paste it:
    set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a
The password is only ever sent as a Basic-auth header; it is never printed.

Why this exists: the runbook command it replaces curled from INSIDE the sonarqube pod with `$SONAR_ADMIN_PW`, which the
pod does not carry — it returned 401, so it had never worked. Exit: 0 ok / gate passed · 1 gate FAILED · 2 cannot read.
precheck exits 0 clean · 1 issues or hotspots found (named) · 2 could not scan (missing file, scanner failure, nothing
analysed, or a cleanup that left the project or token behind).
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter

# Plain HTTP on purpose — the NodePort is the ONLY machine path: the HTTPS ingress (sonarqube.weyland.lab) is behind
# Keycloak forward-auth and answers an API call with a 307 to the browser login. LAN-only; reviewed SAFE in Sonar.
SONAR_URL = os.environ.get("SONAR_URL", "http://mother.weyland.lab:30969").rstrip("/")
PROJECT = "weyland-lab"
HOTSPOTS = "hotspots/search"
ISSUES = "issues/search"


class CannotRead(Exception):
    pass


def _call(method: str, path: str, params: dict) -> dict:
    pw = os.environ.get("SONAR_ADMIN_PW")
    if not pw:
        raise CannotRead("SONAR_ADMIN_PW is not set — load scripts/.env first (set -a && . scripts/.env && set +a)")
    query = urllib.parse.urlencode(params)
    url = f"{SONAR_URL}/api/{path.strip('/')}" + (f"?{query}" if method == "GET" else "")
    auth = base64.b64encode(f"admin:{pw}".encode()).decode()
    data = query.encode() if method == "POST" else None
    req = urllib.request.Request(url, data=data, method=method, headers={"Authorization": f"Basic {auth}"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read()
            return json.loads(body) if body else {}   # a POST answers 204 with no body
    except urllib.error.HTTPError as exc:
        raise CannotRead(f"{method} /api/{path} -> HTTP {exc.code}: {exc.read()[:300]!r}") from exc
    except (OSError, ValueError) as exc:   # OSError covers urllib.error.URLError
        raise CannotRead(f"{method} /api/{path} failed: {exc}") from exc


def get(path: str, params: dict) -> dict:
    return _call("GET", path, params)


def review_safe(path: str, reason: str, project: str = PROJECT) -> int:
    """Mark every new-code TO_REVIEW hotspot in `path` REVIEWED/SAFE, with `reason` as the review comment."""
    hs = get(HOTSPOTS, {"projectKey": project, "inNewCodePeriod": "true", "status": "TO_REVIEW", "ps": 100})
    mine = [h for h in hs.get("hotspots", []) if h["component"].split(":", 1)[-1] == path]
    if not mine:
        print(f"sonar_api: no new-code hotspots to review in {path}", file=sys.stderr)
        return 2
    for h in mine:
        _call("POST", "hotspots/change_status",
              {"hotspot": h["key"], "status": "REVIEWED", "resolution": "SAFE", "comment": reason})
        print(f"reviewed SAFE {path}:{h.get('line', '?')} {h['key']}")
    return 0


def gate(project: str) -> int:
    st = get("qualitygates/project_status", {"projectKey": project})["projectStatus"]
    print(f"gate {project}: {st['status']}")
    for c in st.get("conditions", []):
        print(f"  {c['status']} {c['metricKey']} {c.get('actualValue')} ({c.get('comparator')} {c.get('errorThreshold')})")
    iss = get(ISSUES, {"componentKeys": project, "inNewCodePeriod": "true", "resolved": "false", "ps": 100})
    print(f"new-code issues: {iss['total']}")
    for i in iss["issues"]:
        where = f"{i['component'].split(':', 1)[-1]}:{i.get('line', '?')}"
        print(f"  {i['severity']} {i['rule']} {where} — {i['message'][:120]}")
    hs = get(HOTSPOTS, {"projectKey": project, "inNewCodePeriod": "true", "status": "TO_REVIEW", "ps": 50})
    print(f"hotspots to review: {hs['paging']['total']}")
    for h in hs.get("hotspots", []):
        print(f"  {h['vulnerabilityProbability']} {h['component'].split(':', 1)[-1]}:{h.get('line', '?')} — {h['message'][:120]}")
    return 0 if st["status"] == "OK" else 1


SCANNER_IMAGE = "sonarsource/sonar-scanner-cli:latest"   # the image the CI sonar-gate step runs
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _exclusions() -> list:
    """`sonar.exclusions` from the project's sonar-project.properties: the pre-check must scan what the CI gate scans
    (it excludes **/*.yaml, Dockerfiles, Terraform…). Unreadable → no exclusions, which only scans MORE (stricter)."""
    path = os.environ.get("SONAR_PROJECT_PROPERTIES", os.path.join(REPO_ROOT, "sonar-project.properties"))
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                if line.strip().startswith("sonar.exclusions="):
                    return [x.strip() for x in line.split("=", 1)[1].split(",") if x.strip()]
    except OSError:
        pass
    return []


def _excluded(path: str, patterns: list) -> bool:
    """Ant-style match as Sonar does it: `**/` = any leading dirs (or none), `**` = anything, `*` = within a segment."""
    for pat in patterns:
        rx, i = "", 0
        while i < len(pat):
            if pat.startswith("**/", i):
                rx, i = rx + "(?:.*/)?", i + 3
            elif pat.startswith("**", i):
                rx, i = rx + ".*", i + 2
            elif pat[i] == "*":
                rx, i = rx + "[^/]*", i + 1
            elif pat[i] == "?":
                rx, i = rx + "[^/]", i + 1
            else:
                rx, i = rx + re.escape(pat[i]), i + 1
        if re.fullmatch(rx, path):
            return True
    return False


# File types the server's analysers never index (no shell/bats/Markdown/data analyser on this Community server).
NOT_ANALYSED = frozenset({".sh", ".bash", ".bats", ".md", ".txt", ".tsv", ".csv", ".service", ".timer", ".conf",
                          ".toml",   # .toml: no Sonar analyser — a toml-only scan analysed 0 files (2026-10-24)
                          ".gradle"})  # a Groovy Gradle script: no Groovy analyser, a scan analysed 0 files (2026-12-04)


def _run_scanner(src: str, key: str, token: str) -> tuple:
    """sonar-scanner over `src` as project `key`; returns (exit code, output). Host network: the container must resolve
    mother.weyland.lab (on the default bridge it could not, 2026-10-12). Runs as the invoking user; token via env."""
    cmd = ["docker", "run", "--rm", "--network", "host", "--user", f"{os.getuid()}:{os.getgid()}",
           "-e", "SONAR_TOKEN", "-e", "HOME=/tmp", "-v", f"{src}:/usr/src", SCANNER_IMAGE,
           f"-Dsonar.projectKey={key}", f"-Dsonar.host.url={SONAR_URL}", "-Dsonar.python.version=3.12",
           "-Dsonar.working.directory=/tmp/.scannerwork"]
    r = subprocess.run(cmd, env=dict(os.environ, SONAR_TOKEN=token), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def _await_analysis(key: str, timeout: int = 300, poll: int = 3) -> str:
    """Wait for Sonar to PROCESS the uploaded report: the scanner returns at upload, and a read before processing finds
    a project with 0 files (2026-10-13). Returns the final task status, or "TIMEOUT"."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        ce = get("ce/component", {"component": key})
        current = ce.get("current") or {}
        if not ce.get("queue") and current.get("status"):
            return current["status"]
        time.sleep(poll)
    return "TIMEOUT"


def _scan_and_report(src: str, key: str, token: str) -> int:
    rc, output = _run_scanner(src, key, token)
    if rc != 0:
        errors = [ln for ln in output.splitlines() if "ERROR" in ln] or output.splitlines()[-5:]
        print("sonar_api: precheck scanner failed (exit %d):\n  %s" % (rc, "\n  ".join(errors)), file=sys.stderr)
        return 2
    status = _await_analysis(key)
    if status != "SUCCESS":
        print(f"sonar_api: precheck analysis did not complete: {status}", file=sys.stderr)
        return 2
    measures = get("measures/component", {"component": key, "metricKeys": "files"})["component"]["measures"]
    scanned = int(next((m["value"] for m in measures if m["metric"] == "files"), "0"))
    if scanned == 0:
        print("sonar_api: precheck scanned 0 files — analysed nothing, which is not clean", file=sys.stderr)
        return 2
    new_iss, open_iss = _split_open(get(ISSUES, {"componentKeys": key, "resolved": "false", "ps": 500})
                                    .get("issues", []))
    new_hs, known, open_hs = _split_reviewed(get(HOTSPOTS, {"projectKey": key, "ps": 500}).get("hotspots", []))
    try:
        open_iss, edited_iss = _on_edited_lines(open_iss)
        open_hs, edited_hs = _on_edited_lines(open_hs)
    except CannotRead as exc:
        print(f"sonar_api: precheck cannot tell which lines this change edits ({exc}), so an \"already open\" finding "
              "on an edited line, which CI counts as new code, cannot be ruled out", file=sys.stderr)
        return 2
    return _report(scanned, new_iss + edited_iss, open_iss, new_hs + edited_hs, known, open_hs,
                   edited=edited_iss + edited_hs)


EDITED_NOTE = " (already open, but on a line this change edits — CI counts it as new code)"


def _report(scanned, new_iss, open_iss, new_hs, known, open_hs, edited) -> int:
    """Print every finding and the verdict line; 0 clean, 1 findings."""
    for i in new_iss:
        note = EDITED_NOTE if i in edited else ""
        print(f"  {i['severity']} {i['rule']} {_path(i)}:{i.get('line', '?')} — {i['message'][:120]}{note}")
    for i in open_iss:
        print(f"  already open on {PROJECT}: {_path(i)}:{i.get('line', '?')} — {i['rule']} {i['message'][:100]}")
    for h in new_hs:
        note = EDITED_NOTE if h in edited else ""
        print(f"  {h['vulnerabilityProbability']} {_path(h)}:{h.get('line', '?')} — {h['message'][:120]}{note}")
    for h in known:
        print(f"  already reviewed SAFE on {PROJECT}: {_path(h)}:{h.get('line', '?')} — {h['message'][:120]}")
    for h in open_hs:
        print(f"  already open on {PROJECT}: {_path(h)}:{h.get('line', '?')} — {h['message'][:120]}")
    verdict = "clean" if not new_iss and not new_hs else "FINDINGS"
    tail = "".join(f", {n} {what}" for n, what in ((len(open_iss) + len(open_hs), "already open"),
                                                  (len(known), "already reviewed")) if n)
    print(f"precheck: {verdict} ({scanned} files scanned, {len(new_iss)} issues, {len(new_hs)} hotspots{tail})")
    return 0 if verdict == "clean" else 1


def _path(finding: dict) -> str:
    return finding["component"].split(":", 1)[-1]


def _split_open(issues: list) -> tuple:
    """(new, already open on the real project). A scratch project has no new-code period, so an edit to a big file
    reports every finding the file already has — 19 for a 3-line change to one service (2026-10-13, B207). Those are
    the CI gate's OLD code, not this change's; matched on file + rule + message (lines move)."""
    if not issues:
        return [], []
    keys = ",".join(sorted({f"{PROJECT}:{_path(i)}" for i in issues}))
    live = get(ISSUES, {"componentKeys": keys, "resolved": "false", "ps": 500}).get("issues", [])
    seen = {(_path(i), i.get("rule"), i.get("message")) for i in live}
    new = [i for i in issues if (_path(i), i.get("rule"), i.get("message")) not in seen]
    return new, [i for i in issues if i not in new]


def _on_edited_lines(findings: list) -> tuple:
    """(still already open, on a line this change edits). "Already open" is matched on file + rule + message, which is
    right for old code but wrong for a line the change touched: CI's gate counts that line as NEW code, so the finding
    fails it. Found 2026-10-16 when CI #387 and #388 both failed on an S1192 the precheck had listed as already open —
    each time the edit had touched a line carrying a duplicated literal."""
    if not findings:
        return [], []
    changed = _changed_lines(sorted({_path(f) for f in findings}))
    edited = [f for f in findings if f.get("line") in changed.get(_path(f), set())]
    return [f for f in findings if f not in edited], edited


def _changed_lines(paths: list) -> dict:
    """{repo-relative path: line numbers changed or added} in the working tree against SONAR_PRECHECK_BASE (default
    origin/main), read from `git diff -U0`'s new-side hunks. Raises CannotRead when git cannot answer."""
    base = os.environ.get("SONAR_PRECHECK_BASE", "origin/main")
    try:
        r = subprocess.run(["git", "diff", "-U0", "--no-color", base, "--", *paths], capture_output=True, text=True)
    except FileNotFoundError as exc:
        raise CannotRead("git is not installed") from exc
    if r.returncode != 0:
        raise CannotRead(f"git diff {base}: {(r.stderr or r.stdout).strip()[:200]}")
    out, current = {}, None
    for line in r.stdout.splitlines():
        if line.startswith("+++ "):
            current = None if line == "+++ /dev/null" else line[4:].removeprefix("b/")
        elif line.startswith("@@") and current:
            new_side = line.split("+", 1)[1].split(" ", 1)[0]
            start, _, count = new_side.partition(",")
            n = int(count) if count else 1
            out.setdefault(current, set()).update(range(int(start), int(start) + n))
    return out


def _split_reviewed(hotspots: list) -> tuple:
    """(new, already reviewed SAFE, already open TO_REVIEW) against the real project. A scratch project knows no
    review history, so a hotspot reviewed SAFE on weyland-lab comes back every time, and one still TO_REVIEW there is
    old code, not this change's (11 on one service, 2026-10-13). Lines move, so the match is file + rule + message,
    and it is COUNTED: N reviewed on the project cover at most N in this scan, and the rest are new (2026-11-19: a 4th
    http:// URL in a file with 3 reviewed passed this check and failed CI #696's gate). Which of several identical
    ones is reported as new is by line order, since lines do not identify them."""
    if not hotspots:
        return [], [], []
    files = ",".join(sorted({_path(h) for h in hotspots}))

    def counts(params):
        return Counter((_path(h), h.get("ruleKey"), h.get("message"))
                       for h in get(HOTSPOTS, {"projectKey": PROJECT, "files": files, "ps": 500, **params})
                       .get("hotspots", []))
    safe, to_review = counts({"status": "REVIEWED", "resolution": "SAFE"}), counts({"status": "TO_REVIEW"})
    new, known, open_ = [], [], []
    for h in sorted(hotspots, key=lambda h: (_path(h), h.get("line") or 0)):
        k = (_path(h), h.get("ruleKey"), h.get("message"))
        if safe[k] > 0:
            safe[k] -= 1
            known.append(h)
        elif to_review[k] > 0:
            to_review[k] -= 1
            open_.append(h)
        else:
            new.append(h)
    return new, known, open_


def _repo_rel(f: str) -> str:
    """A path as findings should name it: repo-relative, or the bare name for a file outside the repo."""
    rel = os.path.relpath(f)
    return os.path.basename(f) if rel.startswith("..") else rel


def _precheck_targets(files: list):
    """(files to scan, None), or ([], exit code) when there is nothing to scan or the input is unusable."""
    if not files:
        print("sonar_api: precheck <file> [file ...] — name the changed files", file=sys.stderr)
        return [], 2
    missing = [f for f in files if not os.path.isfile(f)]
    if missing:
        print(f"sonar_api: precheck: not a file: {', '.join(missing)}", file=sys.stderr)
        return [], 2
    patterns = _exclusions()
    excluded = sorted(_repo_rel(f) for f in files if _excluded(_repo_rel(f), patterns))
    if excluded:
        print(f"precheck: {len(excluded)} excluded by sonar-project.properties: {' '.join(excluded)}")
        files = [f for f in files if _repo_rel(f) not in excluded]
    if not files:
        print("precheck: nothing for Sonar to analyse (every file is excluded by sonar-project.properties)")
        return [], 0
    # Only KNOWN non-analysed types skip the scan; anything else is scanned, and 0 files analysed then fails closed.
    # A shell + Markdown change otherwise could never print `clean` (2026-10-13).
    exts = {os.path.splitext(f)[1].lower() for f in files}
    if exts <= NOT_ANALYSED:
        print(f"precheck: nothing for Sonar to analyse ({len(files)} files: {' '.join(sorted(exts))})")
        return [], 0
    return files, None


def _scratch_scan(files: list, binaries: list) -> int:
    """Copy `files` (repo-relative paths kept, so findings name the real file) and any Java class dirs into a temp
    tree, scan it as a throwaway project, and always delete the project and revoke its token."""
    key = f"{PROJECT}-precheck-{os.getpid()}"
    with tempfile.TemporaryDirectory(prefix="sonar-precheck-") as src:
        for f in files:
            rel = _repo_rel(f)
            os.makedirs(os.path.join(src, os.path.dirname(rel)), exist_ok=True)
            shutil.copy(f, os.path.join(src, rel))
        _stage_java_binaries(src, binaries)
        token = _call("POST", "user_tokens/generate", {"name": key})["token"]
        try:
            result = _scan_and_report(src, key, token)
        finally:
            cleaned = _precheck_cleanup(key) == 0
    return result if cleaned else 2


def precheck(files: list) -> int:
    """Scan `files` in a throwaway project with the server's default profiles (the ones weyland-lab uses) and report
    every finding. The verdict is the findings, never the scratch project's gate: a first analysis has no new-code
    period, so that gate passed with a CRITICAL issue open (2026-10-12). Project and token are always removed."""
    files, done = _precheck_targets(files)
    if done is not None:
        return done
    binaries, uncompiled = _java_class_dirs(files)
    if uncompiled:
        print("sonar_api: precheck: the Java analyzer needs compiled classes, and these Maven modules have none — "
              "compile first, then re-run:\n  " + "\n  ".join(
                  f"(cd {m} && mvn -q -B -DskipTests test-compile)" for m in uncompiled), file=sys.stderr)
        return 2
    return _scratch_scan(files, binaries)


BINARIES_DIR = ".precheck-binaries"


# B263: the shared JVM module has no build of its own. Its byte-identical synced copies are compiled in this golden
# path (test-java compiles it in CI), so a shared .java file binds to that path's classes; sonar-project.properties
# lists the same directories in sonar.java.binaries.
SHARED_JAVA = os.path.join("golden-paths-shared", "java")
SHARED_JAVA_BUILT_IN = os.path.join("golden-paths", "java", "spring-boot")


def _maven_module(path: str):
    """The nearest directory at or above `path` that holds a pom.xml, or None (shared Java: SHARED_JAVA_BUILT_IN)."""
    rel = os.path.relpath(os.path.abspath(path))
    if rel == SHARED_JAVA or rel.startswith(SHARED_JAVA + os.sep):
        return os.path.abspath(SHARED_JAVA_BUILT_IN)
    d = os.path.dirname(os.path.abspath(path))
    while True:
        if os.path.isfile(os.path.join(d, "pom.xml")):
            return d
        parent = os.path.dirname(d)
        if parent == d:
            return None
        d = parent


def _java_class_dirs(files: list) -> tuple:
    """For the .java files among `files`: ([[class dirs of one module], ...], [uncompiled modules]). Sonar's Java
    analyzer refuses .java without sonar.java.binaries (observed 2026-11-09, B151), so a module with no
    target/classes cannot be prechecked until it is compiled."""
    modules = sorted({m for m in (_maven_module(f) for f in files if f.endswith(".java")) if m})
    binaries, uncompiled = [], []
    for m in modules:
        dirs = [os.path.join(m, "target", d) for d in ("classes", "test-classes")
                if os.path.isdir(os.path.join(m, "target", d))]
        if os.path.join(m, "target", "classes") not in dirs:
            uncompiled.append(os.path.relpath(m))
        else:
            binaries.append(dirs)
    return binaries, uncompiled


def _stage_java_binaries(src: str, binaries: list) -> None:
    """Copy each module's class dirs into the scratch tree and point sonar.java.binaries at them."""
    if not binaries:
        return
    paths = []
    for i, dirs in enumerate(binaries):
        for d in dirs:
            rel = f"{BINARIES_DIR}/{i}/{os.path.basename(d)}"
            shutil.copytree(d, os.path.join(src, rel))
            paths.append(rel)
    with open(os.path.join(src, "sonar-project.properties"), "w", encoding="utf-8") as fh:
        fh.write(f"sonar.java.binaries={','.join(paths)}\n")


def _precheck_cleanup(key: str) -> int:
    """Delete the scratch project (absent is fine: a failed scan never created it) and revoke the token (must work)."""
    try:
        _call("POST", "projects/delete", {"project": key})
    except CannotRead as exc:
        if "404" not in str(exc):
            print(f"sonar_api: precheck could not delete project {key}: {exc}", file=sys.stderr)
            return 2
    try:
        _call("POST", "user_tokens/revoke", {"name": key})
    except CannotRead as exc:
        print(f"sonar_api: precheck could not revoke token {key} — revoke it in Sonar (My Account → Security): {exc}",
              file=sys.stderr)
        return 2
    return 0


def main(argv: list) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        if argv[0] == "gate":
            return gate(argv[1] if len(argv) > 1 else PROJECT)
        if argv[0] == "precheck":
            return precheck(argv[1:])
        if argv[0] == "review-safe":
            if len(argv) < 3 or not argv[2].strip():
                print("sonar_api: review-safe <file> <reason> — a reason is required (it is the review record)",
                      file=sys.stderr)
                return 2
            return review_safe(argv[1], " ".join(argv[2:]))
        params = {}
        for kv in argv[1:]:
            if "=" not in kv:
                print(f"bad parameter {kv!r} — use key=value", file=sys.stderr)
                return 2
            k, v = kv.split("=", 1)
            params[k] = v
        print(json.dumps(get(argv[0], params), indent=2))
        return 0
    except CannotRead as exc:
        print(f"sonar_api: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
