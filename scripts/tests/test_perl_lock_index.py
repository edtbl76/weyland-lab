"""perl-lock-index.py (2026-12-22): make the Perl golden path's cpanfile pins a real lock.

The cpanfile pins every distribution, transitive ones too (B268), but cpanm resolves an unversioned dependency to the
NEWEST release on CPAN whenever it meets the dependent first. Perl's per-run hash order decides which comes first, so on
2026-12-22 (Future-AsyncAwait 0.73, released that day, needing XS::Parse::Keyword 0.52 against our 0.51) a clean
install failed 6 runs out of 6. The cure is the one Carton uses: an index file (02packages format) holding exactly the
pinned releases, passed to cpanm as --mirror-index, so every module resolves to its pin whatever the order.

The metacpan answer shapes in the stubs below were observed live on 2026-12-22 (release Future-AsyncAwait-0.71).
"""
import importlib.util
import pathlib

import pytest

_PATH = pathlib.Path(__file__).resolve().parents[1] / "perl-lock-index.py"

CPANFILE = """\
requires 'perl', '5.040';
requires 'Future::AsyncAwait', '== 0.71';  # Future-AsyncAwait-0.71
requires 'isa', '== 2.001';  # isa-2.001

feature 'integration', 'the integration tier' => sub {
  requires 'DBD::Pg', '== 3.21.2';  # DBD-Pg-3.21.2
};
"""

RELEASES = {
    "Future-AsyncAwait-0.71": {
        "download_url": "https://cpan.metacpan.org/authors/id/P/PE/PEVANS/Future-AsyncAwait-0.71.tar.gz",
        "modules": [("Future::AsyncAwait", "0.71"), ("Future::AsyncAwait::ExtensionBuilder", "0.71")],
    },
    "isa-2.001": {
        "download_url": "https://cpan.metacpan.org/authors/id/T/TO/TOBYINK/isa-2.001.tar.gz",
        "modules": [("isa", "2.001")],
    },
    "DBD-Pg-3.21.2": {
        "download_url": "https://cpan.metacpan.org/authors/id/T/TU/TURNSTEP/DBD-Pg-3.21.2.tar.gz",
        "modules": [("DBD::Pg", "v3.21.2"), ("Bundle::DBD::Pg", None)],
    },
}


@pytest.fixture
def pli():
    spec = importlib.util.spec_from_file_location("perl_lock_index", _PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _fetch(name):
    return RELEASES.get(name)


def test_pins_are_read_from_every_requires_line_including_features(pli):
    assert pli.pinned_releases(CPANFILE) == ["Future-AsyncAwait-0.71", "isa-2.001", "DBD-Pg-3.21.2"]


def test_the_index_maps_every_module_to_its_pinned_release_in_cpanm_format(pli):
    text = pli.render_index(pli.build_entries(CPANFILE, _fetch))
    lines = text.splitlines()
    body = lines[lines.index("") + 1:]
    assert body == [
        "Bundle::DBD::Pg undef T/TU/TURNSTEP/DBD-Pg-3.21.2.tar.gz",
        "DBD::Pg v3.21.2 T/TU/TURNSTEP/DBD-Pg-3.21.2.tar.gz",
        "Future::AsyncAwait 0.71 P/PE/PEVANS/Future-AsyncAwait-0.71.tar.gz",
        "Future::AsyncAwait::ExtensionBuilder 0.71 P/PE/PEVANS/Future-AsyncAwait-0.71.tar.gz",
        "isa 2.001 T/TO/TOBYINK/isa-2.001.tar.gz",
    ]
    assert "Line-Count: 5" in lines


def test_a_release_metacpan_does_not_know_fails_instead_of_writing_a_partial_lock(pli):
    def fetch(name):
        return None if name == "isa-2.001" else RELEASES[name]

    with pytest.raises(pli.LockError, match="isa-2.001"):
        pli.build_entries(CPANFILE, fetch)


def test_a_release_with_no_indexed_module_fails(pli):
    def fetch(name):
        return dict(RELEASES[name], modules=[]) if name == "isa-2.001" else RELEASES[name]

    with pytest.raises(pli.LockError, match="no indexed module"):
        pli.build_entries(CPANFILE, fetch)


def test_two_pinned_releases_claiming_one_module_fail(pli):
    def fetch(name):
        rel = RELEASES[name]
        if name == "isa-2.001":
            return dict(rel, modules=[("isa", "2.001"), ("Future::AsyncAwait", "9")])
        return rel

    with pytest.raises(pli.LockError, match="Future::AsyncAwait"):
        pli.build_entries(CPANFILE, fetch)


def test_check_passes_when_the_index_holds_exactly_the_pinned_releases(pli):
    index = pli.render_index(pli.build_entries(CPANFILE, _fetch))
    assert pli.check(CPANFILE, index) == []


def test_check_names_a_pin_the_index_lacks_and_a_release_the_cpanfile_dropped(pli):
    index = pli.render_index(pli.build_entries(CPANFILE, _fetch))
    bumped = CPANFILE.replace("'== 2.001';  # isa-2.001", "'== 2.002';  # isa-2.002")
    problems = pli.check(bumped, index)
    assert any("isa-2.002" in p and "not in the index" in p for p in problems)
    assert any("isa-2.001" in p and "not pinned" in p for p in problems)


def test_check_fails_on_an_empty_index(pli):
    assert pli.check(CPANFILE, "")
