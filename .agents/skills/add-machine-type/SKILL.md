---
name: add-machine-type
description: Add, update, or remove Google Compute Engine machine types (and new machine series) in the gcosts pricing build. Use when handling a "Machine types 'machinetypes.csv' changed" / "New machine type(s) ..." issue, or when asked to add pricing for a new GCE machine type or series (e.g. Z4M, C4N, M4N, G4, m4-hypermem).
---

# Add new Compute Engine machine types

Machine type changes are detected daily by `tools/check.sh` (workflow `check-changes.yml`), which opens an
issue listing `Added:` / `Deleted:` lines from `tools/machinetypes.csv` in the format
`name;vCPUs;shared_cpu;memory_GB;deprecated;zone` plus a Todo checklist. Your job is to make
`pricing.yml` (consumed by the `gcosts` CLI) price those machine types correctly.

Reference implementations (read the diff of the closest match before starting):

| Case | Example | Commit |
|---|---|---|
| New sizes of an existing series (only `gcp.yml`) | `m4-hypermem-16/32/64` (#360) | `50a1604` |
| New series with own CPU/RAM SKUs | C4N and M4N (#478) | `08440e7` |
| New series with bundled Local SSD and variants | Z4D | `1650fce` |
| New series with mandatory SSD, metal, no Windows, offline test | Z4M (#520, PR #535) | `18a0c5d` |
| Accelerator series (GPU key, no public price at first) | G4 (#398, PR #457) | `d90a2a5` |

## Key files

| File | Purpose |
|---|---|
| `build/gcp.yml` | Master data: `compute.instance.<machine>` with `cpu`, `ram` (GB), optional `local-ssd` (GiB), GPU keys (`a100`, `l4`, `rtx6000`, ...), optional `type`. |
| `build/mapping.csv` | Maps Billing SKU descriptions (SQL `LIKE` with `%`) to mapping IDs like `gce.compute.cpu.<series>[.1y\|.3y\|.spot]`. Format: `MAPPING,Compute Engine,Compute,<GROUP>,<SKU_DESCRIPTION pattern>,`. Grouped by CPU, RAM, GPU, LocalSSD sections; alphabetical. Later rows win on conflicts. |
| `build/pricing.pl` | Generator. Machine `$type` = text before the first `-` (or `type:` in `gcp.yml`). Each series has an `elsif ($type eq '<series>')` block filling `%mappings`, `%mappings_1y`, `%mappings_3y`, `%mappings_spot` and optionally sustained use discounts (SUD). OS licenses are handled in a later loop (`@operating_systems`). |
| `build/skus.db` | Local SQLite export of Billing SKUs (gitignored). Created by `build/skus.sh` (needs a Cloud Billing API key). |
| `pricing.yml` | Released pricing file (committed). Regenerated weekly by `build-pricing.yml`. |
| `t/01_<region>-<series>.yml`, `t/test.sh` | `gcosts calc` usage files and expected cost prefixes (`'<name>,<integer cost>'`). |
| `README.md` | Supported machine series list and "Over **N automated tests**" count. |

## Workflow

### 1. Read the issue and the docs

```bash
gh issue view <N>
bash .agents/skills/add-machine-type/scripts/inspect.sh <N>
```

`inspect.sh` lists every added/deleted type, whether it is already in `gcp.yml`, whether `pricing.pl`
has a handler for the series, how many `mapping.csv` rows exist, the regions from
`tools/machinetyperegion.csv`, all matching SKUs in `build/skus.db` (mapped and `-- UNMAPPED --`),
and ready-to-paste `gcp.yml` entries. Use `-t <type>...` for ad-hoc types.

Then confirm hardware and restrictions in the official docs (fetch with `curl` or your web fetch tool):
- https://cloud.google.com/compute/docs/general-purpose-machines
- https://cloud.google.com/compute/docs/compute-optimized-machines
- https://cloud.google.com/compute/docs/memory-optimized-machines
- https://cloud.google.com/compute/docs/storage-optimized-machines
- https://cloud.google.com/compute/docs/accelerator-optimized-machines
- Pricing: https://cloud.google.com/compute/vm-instance-pricing and https://cloud.google.com/products/compute/pricing/...

Look for: bundled Local/Titanium SSD size, attached GPUs, bare metal (`-metal`), suffix variants
(`-lssd`, `-cd` = Cluster Director, reservation only), Spot support, Windows/OS support, SUD
eligibility. Never guess CPU/RAM/SSD/GPU values; `machinetypes.csv` gives CPU and RAM only.

Classify each type:
- **A. New size of an existing series** with the same SKUs: only `gcp.yml` (+ tests).
- **B. Variant of an existing series** (e.g. `-cd`, `-metal`, `-lssd`): `gcp.yml` + check every
  name-based rule in the series block of `pricing.pl` (regexes like `/-metal$/`, Spot/Windows
  exclusions, disk mappings) still applies to the new name.
- **C. New series**: `mapping.csv` + `pricing.pl` + `gcp.yml` + README + tests.
- **D. Deleted types**: remove from `gcp.yml`, tests and `t/test.sh`; `pricing.yml` loses them on regeneration
  (or use `splice-pricing.pl --delete`).
- **No public SKUs yet** (like G4 initially): do not invent prices; report back and leave the issue open.

### 2. SKU data

`build/skus.db` must contain the series' SKUs. If it is missing or too old (check
`inspect.sh` output / file date):

```bash
cd build && make native && bash skus.sh   # needs API_KEY or skus.conf; ~minutes
```

Without an API key, ask the user. As an offline fallback the public catalog
`https://cloud.google.com/__/json/searchskus?currency=USD&filter=<SERIES>` can be used to verify prices
(see `t/z4m_skus.csv` / `t/z4m.t`), but never commit a full `pricing.yml` generated from partial data.

### 3. `build/mapping.csv` (series type C only)

Add 4 rows per component (on-demand, `.1y`, `.3y`, `.spot`) in the CPU, RAM (and GPU/LocalSSD) sections,
copying the closest existing series. Typical SKU descriptions:
`<SERIES> Instance Core running in <Region>`, `<SERIES> Instance Ram running in ...`,
`Commitment v1: <SERIES> Cpu in <Region> for 1 Year`, `... for 3 Years`,
`Spot Preemptible <SERIES> Instance Core running in ...`.
Patterns must not match `Sole Tenancy`, `Reserved`, `Custom`, or other series (e.g. `M4%` would also
match `M4N`). Re-apply the mapping to the existing DB and verify:

```bash
cd build
sqlite3 skus.db "DROP TABLE IF EXISTS mapping;" ".import --csv mapping.csv mapping" && sqlite3 skus.db < mapping.sql
sqlite3 skus.db "SELECT MAPPING, COUNT(*), MIN(SKU_DESCRIPTION) FROM skus WHERE MAPPING LIKE 'gce.%.<series>%' GROUP BY 1;"
```

Every mapping ID should match exactly one SKU per region (counts = number of regions).

### 4. `build/gcp.yml`

Add entries under the series comment (`# <SERIES>: <docs link>`), next to their siblings, ordered by size
like the neighbours. 2-space YAML indent. Include `local-ssd`/GPU keys when bundled.

### 5. `build/pricing.pl` (types B and C)

For a new series add an `elsif ($type eq '<series>')` block next to similar series, e.g.:

```perl
		# C4N
		elsif ($type eq 'c4n') {
			$mappings{     'gce.compute.cpu.c4n'}      = $cpu;
			$mappings_1y{  'gce.compute.cpu.c4n.1y'}   = $cpu;
			$mappings_3y{  'gce.compute.cpu.c4n.3y'}   = $cpu;
			$mappings_spot{'gce.compute.cpu.c4n.spot'} = $cpu;
			$mappings{     'gce.compute.ram.c4n'}      = $ram;
			$mappings_1y{  'gce.compute.ram.c4n.1y'}   = $ram;
			$mappings_3y{  'gce.compute.ram.c4n.3y'}   = $ram;
			$mappings_spot{'gce.compute.ram.c4n.spot'} = $ram;
		}
```

Checklist:
- **SUD**: only N1/N2/N2D/C2/M1/M2-style series get `%sustained_use_discount = %sustained_use_discount_n1|n2 if $add_sud;`. Newer series (C3+, C4*, M3, M4*, Z4*, N4*) get none; check the SUD docs.
- **Spot**: omit `%mappings_spot` for types without Spot (bare metal, reservation-only `-cd`).
- **Bundled SSD**: either add a `local-<series>` storage type (`compute.storage` in `gcp.yml` + disk mapping near `# Z4M Titanium SSD`) or price it inside the block like Z4M (`$local_ssd / $hours_month`, then `$local_ssd = 0` to avoid double charging).
- **OS**: skip unsupported licenses in the OS loop (e.g. `next if ($type eq 'z4m' && $os eq 'windows');`).
- **Tabs**: `pricing.pl` uses tabs for indentation.

`perl -c build/pricing.pl` must pass.

### 6. Generate pricing

```bash
cd build && perl pricing.pl -details=0 > /tmp/pricing.out 2> /tmp/pricing.err; echo $?
grep -c "WARNING" /tmp/pricing.err   # "price is '0'" warnings are normal for regions without the series
cd ..
```

Then update the released `pricing.yml`:
- If `build/skus.db` was **freshly exported** (newer than the last `Pricing updated` commit of `pricing.yml`):
  `mv build/pricing.yml pricing.yml` (same as the Build workflow) and check `cd t && bash diffcheck.sh`.
- Otherwise do a **targeted update** so unrelated prices are not rolled back:

```bash
perl .agents/skills/add-machine-type/scripts/splice-pricing.pl <machine-type>...
git diff --stat pricing.yml   # expect additions only
```

The splicer copies `compute.instance.<type>` and `compute.license.<type>` from `build/pricing.yml`, warns if
a type has no on-demand price in any region (missing SKUs/mapping), and writes the file with `YAML::XS`
(byte-identical round trip of untouched content).

Sanity check prices by hand from SKU rates, e.g. `(vCPU * cpu_rate + RAM * ram_rate) * 730 (+ SSD GiB * ssd_rate_per_month)`,
and against the public pricing page when possible. New sizes of an existing series must scale linearly.

### 7. Tests

- Add instances to the existing `t/01_<region>-<series>.yml` or create one (region where the series is available;
  `europe-west4` by default, otherwise e.g. `us-central1`). Include on-demand, `commitment: 1`, `commitment: 3`
  and `spot: true` (only if Spot exists) variants.
- Add expected values to `MY_CHECKS` in `t/test.sh` under a `# <file>.yml` comment: `'<instance-name>,<integer part of cost>'`.
- If the series has an offline generator test (`t/z4m.t`), extend it (machine list, hardware, Spot rules).

Run:

```bash
perl -c build/pricing.pl
(cd gcosts && make native)
cd t && rm -f costs.csv && ../gcosts/gcosts calc --pricing=../build/pricing.yml < /dev/null > /tmp/calc.out 2>&1; echo $?
bash test.sh | tail -3          # all checks must pass
cd .. && perl t/z4m.t | grep -c "^not ok"   # 0 (if Z4M touched)
```

`gcosts calc` asks interactively before overwriting `t/costs.csv`; delete it first (it is gitignored) or the run aborts.

### 8. Docs and wrap-up

- `README.md`: add a new series to the supported machine series list; update "Over **N automated tests**" to the
  `TESTS` count printed by `t/test.sh`.
- Document special pricing rules for unusual series in `build/README.md` (see the Z4M section).
- Report back with: added types, classification, mapping/SKU evidence, verified example prices, test results, and
  remaining manual Todo items from the issue (e.g. running the
  [Build](https://github.com/Cyclenerd/google-cloud-compute-machine-types/actions/workflows/build.yml) action in
  `Cyclenerd/google-cloud-compute-machine-types`). Reference the issue with `Fixes #<N>` in commits/PRs.
- Do not commit, push, or tick issue checkboxes unless the user asks.
