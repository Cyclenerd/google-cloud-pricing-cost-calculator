# AGENTS.md

Guidance for AI coding agents working in this repository.

## Project overview

Google Cloud Platform pricing and cost calculator:

- `build/` – Generates the pricing file. `skus.go`/`skus.sh` export Cloud Billing SKUs to `skus.db` (SQLite),
  `mapping.csv` + `mapping.sql` map SKU descriptions to mapping IDs, and `pricing.pl` combines them with
  the master data in `gcp.yml` into `build/pricing.yml`. See `build/README.md`.
- `pricing.yml` – Released, committed pricing file. Regenerated weekly by `.github/workflows/build-pricing.yml`.
- `gcosts/` – Go CLI (Cobra) that calculates costs from YAML usage files and `pricing.yml`.
- `t/` – Cost regression tests (`01_<region>-<series>.yml` usage files, expected values in `test.sh`) and
  `z4m.t` (offline Perl test of the pricing generator).
- `tools/` – Scripts exporting GCE metadata (machine types, regions, disks, accelerators) to CSV.
  `check.sh` runs daily (`check-changes.yml`) and opens issues when these CSVs change.
- `usage/` – Example usage files and docs.

## Setup

- Perl 5 with modules from `build/cpanfile` (`App::Options`, `LWP`, `JSON::XS`, `YAML::XS`, `DBD::CSV`, `DBD::SQLite`) and `sqlite3`.
- Go (version in `build/go.mod` / `gcosts/go.mod`) and `golangci-lint`.
- `gh` for reading issues. A Cloud Billing API key is needed only to refresh `build/skus.db` (`build/skus.sh`).

## Build and test

```bash
# Pricing generator
perl -c build/pricing.pl
cd build && perl pricing.pl -details=0     # writes build/pricing.yml (needs build/skus.db)
perl t/z4m.t                               # offline generator test

# gcosts CLI
cd gcosts && make native && ./gcosts --version
cd gcosts && go test ./... && golangci-lint run
cd build  && golangci-lint run

# Cost regression tests (from t/)
cd t && rm -f costs.csv && ../gcosts/gcosts calc --pricing=../build/pricing.yml < /dev/null > /tmp/calc.out 2>&1
cd t && bash test.sh                       # must print "All successful"
```

`gcosts calc` prompts before overwriting `t/costs.csv` and aborts without a TTY, so delete the file first.
`t/gcosts.sh` runs the same flow against `build/pricing.yml`.

## Conventions

- Indentation: tabs for Perl, shell, Go and Makefiles; 2 spaces for YAML (see `.editorconfig`).
- Perl style per `CONTRIBUTING.md` (space before opening curly, align related lines vertically). New Perl
  scripts and CSV files are named `[a-z0-9_]+`.
- Go: `gofmt -s` and `golangci-lint` must pass.
- `.gitignore` ignores `*.yml`/`*.csv`/`*.db`/`*.conf` by default; new committed data files must be whitelisted
  there (`t/*.yml`, `build/gcp.yml`, `build/mapping.csv` and `/pricing.yml` already are).
- Do not regenerate the whole `pricing.yml` from a stale `build/skus.db`; that would roll back prices.
  Only copy `build/pricing.yml` to the root after a fresh SKU export, otherwise update just the affected entries.
- When the number of checks in `t/test.sh` changes, update "Over **N automated tests**" in `README.md`.
- Update documentation (`README.md`, `build/README.md`, `usage/README.md`) together with behaviour changes.
- Pull requests follow `.github/PULL_REQUEST_TEMPLATE.md`.

## Skills

Reusable agent workflows live in `.agents/skills/`:

- `add-machine-type` – Add, update or remove Compute Engine machine types and series (handles the
  automatically created "machinetypes.csv changed" issues). Read `.agents/skills/add-machine-type/SKILL.md`.
