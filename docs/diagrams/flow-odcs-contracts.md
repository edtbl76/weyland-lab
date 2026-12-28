# Flow — ODCS data contracts (B157, B274): one standard, its gates

The mesh had contract SUBSTANCE scattered across dbt tests, Soda checks, and DataHub DataContracts, but no
single declarative standard and nothing that FAILED on a malformed contract. B157 adopted ODCS and gated it; B274
moved the contracts onto standard ODCS v3.1 and added datacontract-cli's `breaking` (CI) and `test` (nightly)
([ADR-0023](../adr/0023-adopt-datacontract-cli-and-standard-odcs-contracts.md)). See the decision doc [data-contracts-odcs.md](../concepts/data-contracts-odcs.md) and the demo
[odcs-contracts.md](../demos/odcs-contracts.md).

## From scattered substance to one contract

```mermaid
flowchart LR
    subgraph substance [the substance the mesh already knows]
        A[Trino information_schema<br/>columns + types]
        B[Soda checks<br/>DQ rules]
        C[dbt schema.yml<br/>descriptions]
        D[DomainConfig<br/>domain + owner]
    end
    A --> G[gen_odcs_contract.py]
    B --> G
    C --> G
    G --> Y[contracts/&lt;domain&gt;/*.odcs.yaml<br/>one ODCS v3.1 per data product]
    D --> Y
    Y --> M[DataHub DataContract<br/>runtime mirror of the assertions]
```

ODCS is the **declarative source** (what is promised); the DataHub DataContract is the **runtime mirror**
(whether it currently holds). Complementary, not redundant.

## The gates, from cheap to live

```mermaid
flowchart TD
    Y[*.odcs.yaml] --> S{lab fields<br/>check-odcs-contracts.sh}
    S -->|malformed / missing field| F1[exit 1, CI fails]
    S -->|toolchain / root missing| F2[exit 2, could not run]
    S -->|ok| BR{standard + compatibility<br/>check_odcs_breaking.py}
    BR -->|not ODCS, or a breaking change<br/>inside one major version| F3[exit 1, CI fails]
    BR -->|shallow clone / tool error| F4[exit 2, fail closed]
    BR -->|ok| PC{products-without-contracts<br/>pytest}
    PC -->|a product has no contract| F5[test fails]
    PC -->|ok| DB{dbt contract: enforced<br/>on the marts}
    DB -->|built type differs from declared| F6[dbt build errors]
    DB -->|ok| NT{nightly 01:50<br/>odcs_contract_test_job}
    NT -->|a column missing or retyped,<br/>a quality rule broken| F7[red run, watchdog alert]
    NT -->|Trino unreachable| F8[red run, never a skip]
    NT -->|ok| OK[every product contracted,<br/>compatible, live-conformant]
```

- **Lab fields** (`check-odcs-contracts.sh`, bats) runs in CI `repo-guards`, no cluster.
- **Standard and compatibility** (`check_odcs_breaking.py`, CI `odcs-breaking`): `datacontract lint` on every
  contract, then `breaking` on every consecutive pair of versions inside the current major, walked from git
  history. A major bump starts a fresh baseline.
- **Products-without-contracts** (`test_product_contract_coverage.py`) fails if a Music/Health/Finance
  product has no contract (10/10 covered).
- **dbt `contract: enforced`** on the marts catches a schema change at `dbt build`.
- **Nightly live test** (`datacontract test` in the Dagster user-code pod, as the `dbt` login, TLS verified against
  the lab CA): each column present and of its declared type, each quality rule holding. It replaced `--check-schema`
  (presence only, by hand), which had missed 4 finance date columns declared `varchar` (2026-12-28).
