"""The Neo4j GraphSpecs (``neo4j_allow`` in each ``datasets_*_transform.py``) must rebuild the SAME graph every run.

``_clear_graph`` wipes a spec's ``clear_labels`` (default: its node labels) with DETACH DELETE before the reload, and
a domain's specs load in sorted dataset order inside one asset. Three rules follow, each a defect found by the B273
store rehearsal (2026-12-16), where a Neo4j rebuilt from lakeFS differed from live:

1. A later spec never clears a label an EARLIER spec's edges touch: lastfm (after fma_tracks) cleared :Artist, so its
   DETACH DELETE took every fma_tracks (:Track)-[:BY]->(:Artist) edge with it (live: 0 BY edges).
2. Every edge has an endpoint its own spec clears, or a re-run CREATEs it twice.
3. A label only one spec makes (a list edge's MERGE'd target included) is cleared by that spec, or nodes no longer in
   silver stay forever: audioset cleared only :Clip, and 1,695 orphan :Label nodes ("['Smash", "crash']") from an old
   comma-splitting parser outlived every rebuild.

The specs are pure literals, so they are read with ``ast`` (no dagster import: this runs in the slim lane).
"""
import ast
import glob
import os

import pytest

_ASSETS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "weyland_pipeline", "assets")


def _domain_specs():
    """{transform module: {dataset: spec}} for every DomainConfig(neo4j_allow=...) literal."""
    found = {}
    for path in sorted(glob.glob(os.path.join(_ASSETS, "datasets_*_transform.py"))):
        with open(path, encoding="utf-8") as fh:
            tree = ast.parse(fh.read())
        for node in ast.walk(tree):
            if isinstance(node, ast.keyword) and node.arg == "neo4j_allow":
                specs = ast.literal_eval(node.value)
                if specs:
                    found[os.path.basename(path)] = specs
    return found


SPECS = _domain_specs()


def _cleared(spec):
    return set(spec.get("clear_labels", [nd["label"] for nd in spec.get("nodes", [])]))


def _made(spec):
    """Every label the spec creates: its nodes and both ends of its edges (a list edge MERGEs its target)."""
    labels = {nd["label"] for nd in spec.get("nodes", [])}
    for ed in spec.get("edges", []):
        labels |= {ed["src"][0], ed["dst"][0]}
    return labels


def test_the_specs_are_found():
    assert {"datasets_music_transform.py", "datasets_finance_transform.py"} <= set(SPECS)


@pytest.mark.parametrize("module", sorted(SPECS))
def test_a_later_spec_never_clears_a_label_an_earlier_specs_edges_touch(module):
    order = sorted(SPECS[module])
    bad = []
    for i, early in enumerate(order):
        touched = {lbl for ed in SPECS[module][early].get("edges", []) for lbl in (ed["src"][0], ed["dst"][0])}
        for late in order[i + 1:]:
            bad += [f"{late} clears :{lbl}, wiping {early}'s edges" for lbl in sorted(_cleared(SPECS[module][late]) & touched)]
    assert bad == []


@pytest.mark.parametrize("module", sorted(SPECS))
def test_every_edge_has_an_endpoint_its_own_spec_clears(module):
    bad = [f"{ds} {ed['rel']}" for ds, spec in sorted(SPECS[module].items()) for ed in spec.get("edges", [])
           if not {ed["src"][0], ed["dst"][0]} & _cleared(spec)]
    assert bad == []


@pytest.mark.parametrize("module", sorted(SPECS))
def test_a_label_only_one_spec_makes_is_cleared_by_it(module):
    specs = SPECS[module]
    bad = []
    for ds, spec in sorted(specs.items()):
        others = set().union(*(_made(s) for d, s in specs.items() if d != ds))
        bad += [f"{ds} never clears :{lbl}" for lbl in sorted(_made(spec) - others - _cleared(spec))]
    assert bad == []
