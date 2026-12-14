#!/usr/bin/env bash

#
# Inspect added/deleted Compute Engine machine types from a "Machine types
# 'machinetypes.csv' changed" issue and report what is missing in this repo.
#
# Usage (from the repository root):
#   bash .agents/skills/add-machine-type/scripts/inspect.sh 532          # GitHub issue number (needs gh)
#   bash .agents/skills/add-machine-type/scripts/inspect.sh - < body.txt # Issue body from stdin
#   bash .agents/skills/add-machine-type/scripts/inspect.sh -t z4m-highmem-192-cd m4-hypermem-2
#

set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
GCP_YML="$ROOT/build/gcp.yml"
PRICING_PL="$ROOT/build/pricing.pl"
MAPPING_CSV="$ROOT/build/mapping.csv"
SKUS_DB="$ROOT/build/skus.db"
MACHINE_TYPES_CSV="$ROOT/tools/machinetypes.csv"
MACHINE_TYPE_REGION_CSV="$ROOT/tools/machinetyperegion.csv"

usage() {
	echo "Usage: $0 <issue-number> | - | -t <machine-type>..." >&2
	exit 1
}
[ $# -ge 1 ] || usage

BODY=""
if [ "$1" = "-" ]; then
	BODY="$(cat)"
elif [ "$1" = "-t" ]; then
	shift
	[ $# -ge 1 ] || usage
	BODY="Added:"
	for MY_TYPE in "$@"; do
		MY_LINE="$(grep -m1 "^$MY_TYPE;" "$MACHINE_TYPES_CSV" 2>/dev/null || echo "$MY_TYPE;?;?;?;;")"
		BODY+=$'\n'"$MY_LINE"
	done
elif [[ "$1" =~ ^[0-9]+$ ]]; then
	BODY="$(gh issue view "$1" --json title,body -q '"# " + .title + "\n" + .body')" || exit 9
else
	usage
fi

# Machine type lines: name;cpus;shared_cpu;memory_gb;deprecated;zone
ADDED=$(echo "$BODY"   | awk '/^Added:/{s=1;next} /^(Deleted|Todo):/{s=0} s && /^[a-z0-9-]+;/' | cut -d';' -f1,2,4 | sort -u)
DELETED=$(echo "$BODY" | awk '/^Deleted:/{s=1;next} /^Todo:/{s=0} s && /^[a-z0-9-]+;/' | cut -d';' -f1,2,4 | sort -u)

in_gcp_yml() { grep -q "^    $1:$" "$GCP_YML"; }

echo "## Added machine types"
[ -n "$ADDED" ] || echo "(none)"
SERIES_LIST=""
while IFS=';' read -r NAME CPU RAM; do
	[ -n "$NAME" ] || continue
	SERIES="${NAME%%-*}"
	SERIES_LIST+="$SERIES"$'\n'
	STATUS="MISSING in gcp.yml"
	in_gcp_yml "$NAME" && STATUS="already in gcp.yml"
	NOTES=""
	[[ "$NAME" == *-metal* ]] && NOTES+=" [bare metal: check Spot/OS support]"
	[[ "$NAME" == *-cd ]]     && NOTES+=" [-cd: Cluster Director, reservation-only]"
	[[ "$NAME" == *-lssd* ]]  && NOTES+=" [bundled Local SSD: add local-ssd]"
	[[ "$NAME" =~ ^(a[0-9]|g[0-9]) ]] && NOTES+=" [accelerator: add GPU key]"
	REGIONS=$(grep -c "^$NAME;" "$MACHINE_TYPE_REGION_CSV" 2>/dev/null)
	printf -- "- %-28s cpu=%-4s ram=%-8s regions=%-3s %s%s\n" "$NAME" "$CPU" "$RAM" "$REGIONS" "$STATUS" "$NOTES"
done <<< "$ADDED"

echo
echo "## Deleted machine types"
[ -n "$DELETED" ] || echo "(none)"
while IFS=';' read -r NAME CPU RAM; do
	[ -n "$NAME" ] || continue
	STATUS="not in gcp.yml"
	in_gcp_yml "$NAME" && STATUS="STILL in gcp.yml (remove it and its tests)"
	printf -- "- %-28s %s\n" "$NAME" "$STATUS"
done <<< "$DELETED"

echo
echo "## Series"
for SERIES in $(echo "$SERIES_LIST" | sort -u); do
	UPPER=$(echo "$SERIES" | tr '[:lower:]' '[:upper:]')
	echo "### $SERIES"
	echo "- Existing machine types in gcp.yml: $(grep -cE "^    $SERIES-[a-z0-9-]+:$" "$GCP_YML")"
	HANDLER=$(grep -nE "\\\$type eq '$SERIES'" "$PRICING_PL" | cut -d: -f1 | tr '\n' ' ')
	if [ -n "$HANDLER" ]; then
		echo "- pricing.pl: handled at line(s) $HANDLER- check special cases (-metal, -cd, Spot, Windows, SUD)"
	else
		echo "- pricing.pl: NO handler for type '$SERIES' (add an elsif block)"
	fi
	echo "- mapping.csv rows: $(grep -ciE "^[a-z.]*\\.$SERIES(\\.|,)" "$MAPPING_CSV")"
	REGIONS=$(grep -E "^$SERIES-" "$MACHINE_TYPE_REGION_CSV" 2>/dev/null | cut -d';' -f6 | sort -u | tr '\n' ' ')
	echo "- Regions (tools/machinetyperegion.csv): ${REGIONS:-unknown}"
	if [ -f "$SKUS_DB" ]; then
		echo "- SKUs in build/skus.db (file date $(date -r "$SKUS_DB" '+%Y-%m-%d'), region suffix stripped):"
		echo "    count | group | mapping | description"
		sqlite3 -separator ' | ' "$SKUS_DB" "
			SELECT COUNT(*), \"GROUP\", COALESCE(MAPPING, '-- UNMAPPED --'),
				SUBSTR(SKU_DESCRIPTION, 1, INSTR(SKU_DESCRIPTION || ' in ', ' in ') - 1)
			FROM skus
			WHERE SVC_DISPLAY_NAME = 'Compute Engine'
				AND (' ' || SKU_DESCRIPTION || ' ') LIKE '% $UPPER %'
			GROUP BY 2, 3, 4
			ORDER BY 2, 4;" | sed 's/^/    /'
	else
		echo "- build/skus.db not found: run build/skus.sh (needs Billing API key) or use the public SKU catalog"
	fi
done

echo
echo "## Suggested gcp.yml entries (verify CPU/RAM/disks/GPUs with the official docs)"
while IFS=';' read -r NAME CPU RAM; do
	[ -n "$NAME" ] || continue
	in_gcp_yml "$NAME" && continue
	[[ "$RAM" =~ ^[0-9.]+$ ]] && RAM=$(awk -v r="$RAM" 'BEGIN { print r + 0 }')
	echo "    $NAME:"
	echo "      cpu: $CPU"
	echo "      ram: $RAM"
done <<< "$ADDED"
