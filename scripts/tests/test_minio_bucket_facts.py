"""scripts/lib/minio-restore-rehearsal/bucket_facts.py (B273 / EMA-380, 2026-12-14): the MinIO bucket rehearsal's
manifests and verdicts. A manifest is what one side read with the bucket's REAL consumer (the Dagster asset's own
reader, or tofu): a header naming the bucket and its item count, then one tab-separated line per item. The verdict
compares the backup copy's manifest with live's. Shapes observed 2026-12-14: 511 KB docs keyed by `source_path`, 169
session summaries with a unique `session_id` and an `ended_at`; `tofu state list` fails on a missing state while
`tofu state pull` returns an empty one."""
import importlib.util
import io
import os

HERE = os.path.dirname(__file__)
spec = importlib.util.spec_from_file_location(
    "bucket_facts", os.path.join(HERE, "..", "lib", "minio-restore-rehearsal", "bucket_facts.py"))
bf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bf)


def _manifest(bucket, readers):
    out = io.StringIO()
    code = bf.main(["manifest", bucket], stdout=out, readers=readers)
    return code, out.getvalue()


def _compare(tmp_path, bucket, restored, live):
    (tmp_path / "r").write_text(restored)
    (tmp_path / "l").write_text(live)
    out = io.StringIO()
    code = bf.main(["compare", bucket, str(tmp_path / "r"), str(tmp_path / "l")], stdout=out)
    return code, out.getvalue().strip()


DOCS = [{"source_path": "aidlc-kb/b.md", "content": "beta"}, {"source_path": "aidlc-kb/a.md", "content": "alpha"}]


def test_kb_manifest_is_the_readers_documents_keyed_by_path_with_a_content_hash():
    code, out = _manifest("aidlc-kb", {"aidlc-kb": lambda: DOCS})
    assert code == 0
    lines = out.splitlines()
    assert lines[0] == "manifest: aidlc-kb items=2"
    assert lines[1].split("\t")[0] == "aidlc-kb/a.md"  # sorted, so both sides line up
    assert lines[1].split("\t")[1] == bf.sha("alpha")
    assert "alpha" not in out  # hashes only: no content leaves the pod


def test_session_manifest_keys_on_session_id_and_carries_ended_at():
    sessions = [{"session_id": "s1", "ended_at": "2026-12-13T10:00:00Z", "total_tokens": 5}]
    _, out = _manifest("ai-sessions", {"ai-sessions": lambda: sessions})
    key, digest, stamp = out.splitlines()[1].split("\t")
    assert (key, stamp) == ("s1", "2026-12-13T10:00:00Z")
    assert len(digest) == 16


def test_a_session_without_an_id_cannot_be_matched_so_the_manifest_refuses():
    code, out = _manifest("ai-sessions", {"ai-sessions": lambda: [{"ended_at": "x"}]})
    assert code == 2
    assert out.startswith("manifest: error=")


def test_a_reader_that_raises_is_an_error_manifest_not_an_empty_one():
    def broken():
        raise ConnectionError("refused")
    code, out = _manifest("aidlc-kb", {"aidlc-kb": broken})
    assert code == 2
    assert out.strip() == "manifest: error=ConnectionError:refused"


def _kb(*pairs):
    return f"manifest: aidlc-kb items={len(pairs)}\n" + "".join(f"{k}\t{bf.sha(c)}\t\n" for k, c in pairs)


def test_kb_copy_identical_to_live_is_ok(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", _kb(("a", "1"), ("b", "2")), _kb(("b", "2"), ("a", "1")))
    assert code == 0
    assert out == "REHEARSAL OK bucket=aidlc-kb items=2 matched=2"


def test_kb_empty_copy_is_a_fail_naming_what_live_holds(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", _kb(), _kb(("a", "1")))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: the copy holds 0 of live's 1 items"


def test_kb_document_whose_content_differs_is_a_fail(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", _kb(("a", "1"), ("b", "2")), _kb(("a", "1"), ("b", "CHANGED")))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: 1 of 2 items differ from live (first: b)"


def test_kb_is_static_so_a_document_only_live_has_is_a_fail(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", _kb(("a", "1")), _kb(("a", "1"), ("c", "3")))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: live has 1 items the copy lacks (first: c)"


def _ses(*rows):
    return f"manifest: ai-sessions items={len(rows)}\n" + "".join(f"{k}\t{d}\t{e}\n" for k, d, e in rows)


def test_sessions_copy_inside_live_is_ok_and_counts_grown_and_added(tmp_path):
    copy = _ses(("s1", "aaaa", "2026-12-13T01:00"), ("s2", "bbbb", "2026-12-13T02:00"))
    live = _ses(("s1", "aaaa", "2026-12-13T01:00"), ("s2", "cccc", "2026-12-14T09:00"), ("s3", "dddd", "2026-12-14T10:00"))
    code, out = _compare(tmp_path, "ai-sessions", copy, live)
    assert code == 0
    assert out == "REHEARSAL OK bucket=ai-sessions items=2 matched=1 grown_since=1 added_since=1"


def test_sessions_rewritten_without_growing_is_a_fail(tmp_path):
    copy = _ses(("s1", "aaaa", "2026-12-13T01:00"))
    live = _ses(("s1", "zzzz", "2026-12-13T01:00"))
    code, out = _compare(tmp_path, "ai-sessions", copy, live)
    assert code == 1
    assert out == "REHEARSAL FAIL facts: 1 of 1 items differ from live (first: s1)"


def test_session_in_the_copy_that_live_never_had_is_a_fail(tmp_path):
    code, out = _compare(tmp_path, "ai-sessions", _ses(("s9", "aaaa", "x")), _ses(("s1", "bbbb", "x")))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: 1 of 1 copied items are not in live (first: s9)"


def test_an_absent_or_errored_live_manifest_is_no_verdict(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", _kb(("a", "1")), "")
    assert code == 2
    assert out.startswith("NOT A PASS: live")
    code, out = _compare(tmp_path, "aidlc-kb", _kb(("a", "1")), "manifest: error=S3Error:denied\n")
    assert code == 2
    assert "S3Error:denied" in out


def test_an_errored_copy_manifest_is_a_fail_not_a_skip(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", "manifest: error=S3Error:NoSuchBucket\n", _kb(("a", "1")))
    assert code == 1
    assert out == "REHEARSAL FAIL read: the consumer could not read the copy (S3Error:NoSuchBucket)"


def test_a_header_that_disagrees_with_its_lines_is_no_verdict(tmp_path):
    code, out = _compare(tmp_path, "aidlc-kb", "manifest: aidlc-kb items=3\na\tx\t\n", _kb(("a", "1")))
    assert code == 2
    assert "truncated" in out


# tofu: one line per stack: stack, lineage, serial, resource count, hash of the sorted `tofu state list`
def _tofu(*rows):
    return f"manifest: tofu-state items={len(rows)}\n" + "".join("\t".join(map(str, r)) + "\n" for r in rows)


STACKS = [("github", "lin-g", 40, 25, "h1"), ("keycloak", "lin-k", 9, 12, "h2")]


def test_tofu_same_state_on_every_stack_is_ok(tmp_path):
    code, out = _compare(tmp_path, "tofu-state", _tofu(*STACKS), _tofu(*STACKS))
    assert code == 0
    assert out == "REHEARSAL OK bucket=tofu-state items=2 matched=2 resources=37"


def test_tofu_live_applied_since_the_copy_is_ok_and_named(tmp_path):
    live = [STACKS[0], ("keycloak", "lin-k", 11, 13, "h9")]
    code, out = _compare(tmp_path, "tofu-state", _tofu(*STACKS), _tofu(*live))
    assert code == 0
    assert out == "REHEARSAL OK bucket=tofu-state items=2 matched=1 resources=37 applied_since=keycloak"


def test_tofu_same_serial_with_other_resources_is_a_fail(tmp_path):
    live = [STACKS[0], ("keycloak", "lin-k", 9, 12, "OTHER")]
    code, out = _compare(tmp_path, "tofu-state", _tofu(*STACKS), _tofu(*live))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: keycloak at serial 9 lists other resources than live"


def test_tofu_other_lineage_or_newer_copy_is_a_fail(tmp_path):
    code, out = _compare(tmp_path, "tofu-state", _tofu(*STACKS), _tofu(STACKS[0], ("keycloak", "lin-X", 9, 12, "h2")))
    assert (code, out) == (1, "REHEARSAL FAIL facts: keycloak is another state (lineage differs from live)")
    code, out = _compare(tmp_path, "tofu-state", _tofu(*STACKS), _tofu(STACKS[0], ("keycloak", "lin-k", 8, 12, "h2")))
    assert (code, out) == (1, "REHEARSAL FAIL facts: keycloak copy serial 9 is newer than live's 8")


def test_tofu_stack_tofu_could_not_list_is_a_fail(tmp_path):
    copy = [STACKS[0], ("keycloak", "ERROR", "No state file was found")]
    code, out = _compare(tmp_path, "tofu-state", _tofu(*copy), _tofu(*STACKS))
    assert code == 1
    assert out == "REHEARSAL FAIL read: tofu could not list keycloak from the copy (No state file was found)"


def test_tofu_empty_state_is_a_fail(tmp_path):
    copy = [STACKS[0], ("keycloak", "lin-k", 9, 0, "h0")]
    code, out = _compare(tmp_path, "tofu-state", _tofu(*copy), _tofu(*STACKS))
    assert code == 1
    assert out == "REHEARSAL FAIL facts: keycloak holds no resources"
