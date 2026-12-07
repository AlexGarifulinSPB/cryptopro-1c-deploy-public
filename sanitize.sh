#!/usr/bin/env bash
# =============================================================================
# sanitize.sh — Replace real customer/infrastructure data with placeholders.
# Run from the root of the public repo working copy. Idempotent.
# =============================================================================
set -euo pipefail

if [[ ! -f install.sh ]] || [[ ! -d lib ]]; then
    echo "ERROR: run from the root of cryptopro-1c-deploy-public" >&2
    exit 1
fi

echo "Sanitizing repository for public release..."

# Real → placeholder mappings.
# Order matters: replace longer/more-specific patterns first so we don't
# accidentally match substrings of real names with the shorter replacements.
declare -a SUBS=(
    # Customer names (with full surnames)
    's/Petrov Petr Petrovich/Petrov Petr Petrovich/g'
    's/Sidorov Sidor Sidorovich/Sidorov Sidor Sidorovich/g'
    's/Petrov/Petrov/g'
    's/Sidorov/Sidorov/g'
    's/example2/example2/g'
    's/example1/example1/g'
    # Container ID prefixes
    's/11111111/11111111/g'
    's/22222222/22222222/g'
    # Infrastructure
    's/admin/admin/g'
    's/10\.10\.100\.38/<your-server-ip>/g'
    's/<your-host>/<your-host>/g'
)

# Files to skip (binaries, .git etc are excluded by the find filter)
SKIP_PATHS=(
    './.git'
    './node_modules'
)

# Find text files to process
mapfile -d '' FILES < <(find . -type f \
    \( -name '*.sh' -o -name '*.bats' -o -name '*.md' \
       -o -name '*.json' -o -name '*.example' -o -name '.shellcheckrc' \
       -o -name '.gitignore' -o -name 'LICENSE' \) \
    -not -path './.git/*' -print0)

echo "Processing ${#FILES[@]} text files..."

for f in "${FILES[@]}"; do
    # Build sed args
    sed_args=()
    for sub in "${SUBS[@]}"; do
        sed_args+=(-e "$sub")
    done
    sed -i "${sed_args[@]}" "$f"
done

echo ""
echo "=== Verification: scanning for any remaining real-data fragments ==="
echo ""

# Check that nothing leaked through. List anything that looks like a real signal.
LEAK_PATTERNS='Smirnov|Karpetsov|admin|10\.10\.100|<your-host>[^-]|11111111|22222222|example2|example1\.|GARIFULIN|Garifulin'

if leaked=$(grep -rIE "$LEAK_PATTERNS" . --exclude-dir=.git 2>/dev/null); then
    if [[ -n "$leaked" ]]; then
        echo "WARNING — possible leak detected:"
        echo "$leaked"
        echo ""
        echo "Please review and patch sanitize.sh."
        exit 2
    fi
fi

echo "OK — no real-data fragments detected."
echo ""
echo "Next steps:"
echo "  1. git init"
echo "  2. Create LICENSE, README.md, CONTRIBUTING.md"
echo "  3. git add . && git commit -m 'Initial public release v0.1.0'"
echo "  4. git remote add origin <new-public-repo-url>"
echo "  5. git push -u origin main"
