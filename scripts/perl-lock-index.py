#!/usr/bin/env python3
"""Make a Perl project's cpanfile pins a real lock: write, or check, its cpanfile.index.

The Perl golden path pins every distribution in its cpanfile, transitive ones too (B268), because CPAN has no lock file.
But cpanm resolves an unversioned dependency to the NEWEST release whenever it meets the dependent before the pin, and
Perl's per-run hash order decides which comes first. On 2026-12-22 Future-AsyncAwait 0.73 (released that day, needing
XS::Parse::Keyword 0.52 against our pinned 0.51) broke a clean install 6 runs out of 6.

The cure is the one Carton uses: an index file in CPAN's 02packages format that maps every module to its PINNED release,
handed to cpanm as `--mirror-index cpanfile.index`, so every module resolves to its pin whatever the order. The
cpanfile stays the source of truth; this file is generated from it, and `check` (CI repo-guards) fails when they differ.

  python3 /home/edwardmangini/IdeaProjects/weyland/scripts/perl-lock-index.py generate golden-paths/perl/mojolicious
  python3 /home/edwardmangini/IdeaProjects/weyland/scripts/perl-lock-index.py check golden-paths/perl/mojolicious

`generate` asks metacpan (fastapi.metacpan.org) for each pinned release's download path and indexed modules; `check`
is offline. Documented in golden-paths/perl/mojolicious/README.md (Dependencies).
"""
import json
import pathlib
import sys
import urllib.request

INDEX_NAME = "cpanfile.index"
METACPAN = "https://fastapi.metacpan.org/v1"


class LockError(Exception):
    pass


def pinned_releases(cpanfile: str) -> list:
    """Every `requires ... '== V';  # Dist-V` line, in file order, the feature blocks included."""
    out = []
    for line in cpanfile.splitlines():
        code, sep, comment = line.partition("#")
        words = code.split()
        if sep and words and words[0] == "requires" and "'==" in code and comment.split():
            out.append(comment.split()[0])
    return out


def _index_path(download_url: str) -> str:
    marker = "/authors/id/"
    if marker not in download_url:
        raise LockError(f"download url {download_url!r} has no {marker}")
    return download_url.split(marker, 1)[1]


def build_entries(cpanfile: str, fetch) -> list:
    """(module, version, path) for every indexed module of every pinned release. Fails closed on anything missing."""
    releases = pinned_releases(cpanfile)
    if not releases:
        raise LockError("the cpanfile pins no release (no `requires ... '== V';  # Dist-V` line)")
    owner, entries = {}, []
    for name in releases:
        rel = fetch(name)
        if not rel:
            raise LockError(f"metacpan does not know the release {name}")
        if not rel.get("modules"):
            raise LockError(f"{name} has no indexed module")
        path = _index_path(rel["download_url"])
        for module, version in rel["modules"]:
            if module in owner:
                raise LockError(f"{module} is claimed by both {owner[module]} and {name}")
            owner[module] = name
            entries.append((module, version if version not in (None, "") else "undef", path))
    return sorted(entries, key=lambda e: e[0])


def render_index(entries: list) -> str:
    header = [
        "File:         02packages.details.txt",
        "Description:  The pinned releases of this project's cpanfile; cpanm --mirror-index reads it.",
        "Columns:      package name, version, path",
        "Written-By:   scripts/perl-lock-index.py generate (do not edit by hand)",
        f"Line-Count: {len(entries)}",
        "",
    ]
    return "\n".join(header + [f"{m} {v} {p}" for m, v, p in entries]) + "\n"


def _indexed_releases(index: str) -> set:
    lines = index.splitlines()
    body = lines[lines.index("") + 1:] if "" in lines else []
    out = set()
    for line in body:
        fields = line.split()
        if len(fields) == 3:
            archive = fields[2].rsplit("/", 1)[-1]
            for ext in (".tar.gz", ".tgz", ".tar.bz2", ".zip"):
                if archive.endswith(ext):
                    archive = archive[: -len(ext)]
                    break
            out.add(archive)
    return out


def check(cpanfile: str, index: str) -> list:
    """Problems, one line each; empty means the index holds exactly the cpanfile's pinned releases."""
    pinned, indexed = set(pinned_releases(cpanfile)), _indexed_releases(index)
    if not indexed:
        return [f"{INDEX_NAME} is empty or unreadable: regenerate it"]
    problems = [f"{r} is pinned in the cpanfile but not in the index" for r in sorted(pinned - indexed)]
    problems += [f"{r} is in the index but not pinned in the cpanfile" for r in sorted(indexed - pinned)]
    return problems


def _post(path: str, body: dict) -> dict:
    req = urllib.request.Request(f"{METACPAN}{path}", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "User-Agent": "weyland-perl-lock"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def metacpan_fetch(name: str):
    hits = _post("/release/_search", {"query": {"term": {"name": name}}, "_source": ["download_url"]})["hits"]["hits"]
    if not hits:
        return None
    files = _post("/file/_search", {
        "query": {"bool": {"must": [{"term": {"release": name}}, {"term": {"module.indexed": True}},
                                    {"term": {"module.authorized": True}}]}},
        "size": 500, "_source": ["module.name", "module.version", "module.indexed", "module.authorized"],
    })["hits"]["hits"]
    modules = {}
    for hit in files:
        for m in hit["_source"].get("module", []):
            if m.get("indexed") and m.get("authorized"):
                modules[m["name"]] = m.get("version")
    return {"download_url": hits[0]["_source"]["download_url"], "modules": sorted(modules.items())}


def main(argv: list) -> int:
    if len(argv) != 3 or argv[1] not in ("generate", "check"):
        print(__doc__.strip().splitlines()[0], file=sys.stderr)
        print("usage: perl-lock-index.py generate|check <project dir holding a cpanfile>", file=sys.stderr)
        return 2
    project = pathlib.Path(argv[2])
    cpanfile = (project / "cpanfile").read_text()
    index_file = project / INDEX_NAME
    try:
        if argv[1] == "generate":
            entries = build_entries(cpanfile, metacpan_fetch)
            index_file.write_text(render_index(entries))
            print(f"perl-lock-index: wrote {index_file} ({len(entries)} modules, "
                  f"{len(pinned_releases(cpanfile))} releases)")
            return 0
        problems = check(cpanfile, index_file.read_text() if index_file.exists() else "")
    except LockError as e:
        print(f"perl-lock-index: FAIL {e}", file=sys.stderr)
        return 1
    for p in problems:
        print(f"perl-lock-index: FAIL {project}: {p}", file=sys.stderr)
    if problems:
        print(f"perl-lock-index: regenerate with: python3 scripts/perl-lock-index.py generate {project}",
              file=sys.stderr)
        return 1
    print(f"perl-lock-index: OK {project} ({len(pinned_releases(cpanfile))} releases)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
