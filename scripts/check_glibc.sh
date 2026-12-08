#!/bin/bash
#
# Verify that a release ELF binary does not require a glibc newer than the
# target baseline.
#
# Usage: check_glibc.sh <binary> <baseline> [label]
#
# Exits 0 when the binary has no versioned glibc references above <baseline>,
# or when the binary is not an ELF executable.  Exits 1 otherwise.

set -e

binary=${1:?usage: check_glibc.sh <binary> <baseline> [label]}
baseline=${2:?usage: check_glibc.sh <binary> <baseline> [label]}
label=${3:-$(basename "${binary}")}

if [ ! -f "${binary}" ]; then
    echo "check_glibc: ${binary}: not found" >&2
    exit 1
fi

# A non-ELF artifact (or a platform without readelf) has no glibc versions.
if ! head -c 4 "${binary}" 2>/dev/null | od -An -tx1 | grep -q '7f 45 4c 46'; then
    exit 0
fi

if ! command -v readelf >/dev/null 2>&1; then
    echo "check_glibc: readelf not found; cannot verify ${label}" >&2
    exit 1
fi

versions=$(
    readelf --dyn-syms --wide "${binary}" 2>/dev/null \
        | sed -n 's/.*GLIBC_\([0-9][0-9.]*\).*/\1/p' \
        | sort -Vu
)

if [ -z "${versions}" ]; then
    exit 0
fi

max=$(printf '%s\n' "${versions}" | tail -n 1)

# sort -V handles 2.9 < 2.15 correctly; string comparison does not.
highest=$(printf '%s\n%s\n' "${baseline}" "${max}" | sort -V | tail -n 1)

if [ "${highest}" != "${baseline}" ]; then
    echo "check_glibc: ${label} requires GLIBC_${max}, baseline is ${baseline}" >&2
    echo "check_glibc: versions found: $(printf '%s ' ${versions})" >&2
    exit 1
fi

echo "check_glibc: ${label} max GLIBC_${max} <= ${baseline}"
