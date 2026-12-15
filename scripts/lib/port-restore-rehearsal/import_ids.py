"""Print `<address> <import id>` for every Port resource in a directory's .tf files (B273 / EMA-380).

The Port restore rehearsal imports every codified resource into an EMPTY tofu state, so the ids must come from the
code alone, never from state. Only a resource block's own top-level attributes count: a scorecard rule's nested
`identifier` is not the scorecard's id. Exit 0 with the list, 2 when a resource has no id, its type is unknown, or
there are no Port resources at all (fail closed: importing nothing proves nothing).

    python3 import_ids.py <tf-dir>
"""
import glob
import os
import re
import sys

HEADER = re.compile(r'^resource\s+"(port_[a-z_]+)"\s+"([^"]+)"\s*\{')
ATTR = re.compile(r'^\s*([a-z_]+)\s*=\s*"([^"]*)"\s*$')
ID_KEYS = {
    "port_blueprint": ("identifier",),
    "port_action": ("identifier",),
    "port_integration": ("installation_id",),
    "port_scorecard": ("blueprint", "identifier"),
}


def _blocks(text):
    """Yield (type, name, top-level string attributes) for each Port resource block."""
    current, depth = None, 0
    for line in text.splitlines():
        if current is None:
            m = HEADER.match(line)
            if m:
                current, depth = (m.group(1), m.group(2), {}), 1
            continue
        if depth == 1:
            a = ATTR.match(line)
            if a:
                current[2].setdefault(a.group(1), a.group(2))
        depth += line.count("{") + line.count("[") - line.count("}") - line.count("]")
        if depth <= 0:
            yield current
            current = None


def import_ids(tf_dir):
    rows, problems = [], []
    for path in sorted(glob.glob(os.path.join(tf_dir, "*.tf"))):
        with open(path, encoding="utf-8") as fh:
            for rtype, name, attrs in _blocks(fh.read()):
                address = f"{rtype}.{name}"
                keys = ID_KEYS.get(rtype)
                if keys is None:
                    problems.append(f"{address}: unknown Port resource type {rtype}, no import id rule")
                    continue
                missing = [k for k in keys if not attrs.get(k)]
                if missing:
                    problems.append(f"{address}: no {', '.join(missing)} attribute to import by")
                    continue
                rows.append((address, ":".join(attrs[k] for k in keys)))
    if not rows and not problems:
        problems.append(f"no Port resources in {tf_dir}/*.tf")
    return sorted(rows), problems


def main(argv):
    if len(argv) != 2:
        print("usage: import_ids.py <tf-dir>", file=sys.stderr)
        return 2
    rows, problems = import_ids(argv[1])
    if problems:
        for p in problems:
            print(p, file=sys.stderr)
        return 2
    for address, rid in rows:
        print(address, rid)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
