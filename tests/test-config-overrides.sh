#!/bin/bash
# Checks how run-claude-sandbox.sh builds its run command, without a
# container runtime: a stub runtime answers "pull" and SANDBOX_DRY_RUN prints
# the command instead of running it.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_DIR}/.claude-sandbox/run-claude-sandbox.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# Stub runtime: every call succeeds and prints nothing.
printf '#!/bin/sh\nexit 0\n' > "${WORK}/stub-runtime"
chmod +x "${WORK}/stub-runtime"

# Sample project with secret-looking and harmless files.
PROJECT="${WORK}/project"
mkdir -p "${PROJECT}/app/config" "${PROJECT}/.git" "${PROJECT}/node_modules/pkg"
touch "${PROJECT}/.env" "${PROJECT}/.env.example" "${PROJECT}/app/.env.local" \
    "${PROJECT}/app/config/server.key" "${PROJECT}/id_ed25519.pub" \
    "${PROJECT}/node_modules/pkg/.env" "${PROJECT}/main.py"

FAILED=0

dry_run() {
    env -u SANDBOX_NETWORK -u SANDBOX_ENV_EXTRA -u SANDBOX_EXPOSE_SECRETS \
        RUNTIME="${WORK}/stub-runtime" CLAUDE_REBUILD_IMAGES=0 \
        SANDBOX_DRY_RUN=true "$@" "${SCRIPT}" "${PROJECT}" 2>&1
}

expect() {
    local name="$1" pattern="$2" output="$3"
    if grep -qE -- "${pattern}" <<< "${output}"; then
        echo "PASS: ${name}"
    else
        echo "FAIL: ${name} (expected /${pattern}/)"
        FAILED=1
    fi
}

reject() {
    local name="$1" pattern="$2" output="$3"
    if grep -qE -- "${pattern}" <<< "${output}"; then
        echo "FAIL: ${name} (unexpected /${pattern}/)"
        FAILED=1
    else
        echo "PASS: ${name}"
    fi
}

echo "Testing run-claude-sandbox.sh configuration handling"
echo "===================================================="

out="$(dry_run)"
expect "default network comes from config-defaults.env" \
    "--network=host " "${out}"
expect "host network prints a warning" "WARNING: network mode 'host'" "${out}"

out="$(dry_run SANDBOX_NETWORK=none)"
expect "environment overrides config-defaults.env" "--network=none " "${out}"
reject "no host warning with network none" "WARNING: network mode" "${out}"

out="$(dry_run SANDBOX_ENV_EXTRA=HTTP_PROXY=http://p:8080,NO_PROXY=localhost)"
expect "first SANDBOX_ENV_EXTRA entry" "-e HTTP_PROXY=http://p:8080 " "${out}"
expect "second SANDBOX_ENV_EXTRA entry" "-e NO_PROXY=localhost " "${out}"

out="$(dry_run)"
expect "masks .env" "/dev/null:/project/\.env:ro" "${out}"
expect "masks nested .env.local" "/dev/null:/project/app/\.env\.local:ro" "${out}"
expect "masks *.key" "/dev/null:/project/app/config/server\.key:ro" "${out}"
reject "keeps .env.example" "/project/\.env\.example" "${out}"
reject "keeps *.pub" "/project/id_ed25519\.pub" "${out}"
reject "skips node_modules" "/project/node_modules" "${out}"

out="$(dry_run SANDBOX_EXPOSE_SECRETS=true)"
reject "SANDBOX_EXPOSE_SECRETS=true disables masking" "/dev/null:/project" "${out}"

echo ""
if [[ "${FAILED}" -ne 0 ]]; then
    echo "Some checks failed"
    exit 1
fi
echo "All checks passed"
