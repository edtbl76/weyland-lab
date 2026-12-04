"""Write the frontends' contract fixture from a record-frontend-contract-fixture.sh run (B269).

    python3 scripts/lib/write_contract_fixture.py <record dir> <out json>

The record dir holds `index` (key, method, path, status per line) and one `<key>.body` per response.
"""

import json
import pathlib
import sys


def main(record_dir: str, out_path: str) -> None:
    tmp, out = pathlib.Path(record_dir), pathlib.Path(out_path)
    responses = {}
    for line in (tmp / "index").read_text().splitlines():
        key, method, path, status = line.split()
        responses[key] = {
            "method": method,
            "path": path,
            "status": int(status),
            "body": json.loads((tmp / f"{key}.body").read_text()),
        }
    if not responses:
        sys.exit("write_contract_fixture: nothing was recorded")
    fixture = {
        "_comment": (
            "CONTRACT FIXTURE (B269): the deep contract's /items answers, recorded from golden-paths/python/fastapi "
            "by scripts/record-frontend-contract-fixture.sh. What the backend says, used to test the frontends' API "
            "calls and to serve their smoke; never counted as backend coverage. Re-record, never hand-edit."
        ),
        "responses": responses,
    }
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(fixture, indent=2, ensure_ascii=False) + "\n")
    print(f"recorded {len(responses)} responses into {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
