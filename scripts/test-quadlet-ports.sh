#!/usr/bin/env bash
# Hermetic tests for scripts/check-quadlet-ports.py.
# Synthetic .container files in a temp dir; touches nothing on the host.
set -euo pipefail

REPO_ROOT="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
CHECKER="${REPO_ROOT}/scripts/check-quadlet-ports.py"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

# case <name> <expected: ok|error> <expected-message-fragment|-> <body>
case_run() {
	local name="$1" expected="$2" fragment="$3" body="$4"
	local dir="${TMP}/${name}"
	mkdir -p "$dir"
	printf '%s\n' "$body" >"${dir}/unit.container"
	local out rc=0
	out="$(python3 "$CHECKER" "$dir" 2>&1)" || rc=$?
	local got="ok"
	(( rc != 0 )) && got="error"
	local ok=1
	[[ "$got" == "$expected" ]] || ok=0
	if [[ "$fragment" != "-" ]] && ! grep -qF -- "$fragment" <<<"$out"; then ok=0; fi
	if (( ok )); then
		echo "  [PASS] ${name}"
		pass=$((pass + 1))
	else
		local detail=""
		[[ "$fragment" != "-" ]] && detail=", fragment: ${fragment}"
		echo "  [FAIL] ${name} (expected ${expected}${detail}, got rc=${rc})"
		printf '    %s\n' "${out//$'\n'/$'\n'    }"
		fail=$((fail + 1))
	fi
}

case_run loopback-ok ok - '[Container]
Image=x
PublishPort=127.0.0.1:61386:3900'

case_run loopback-ok-non-dx ok - '[Container]
Image=x
PublishPort=127.0.0.1:9225:9225'

case_run loopback-ok-udp ok - '[Container]
Image=x
PublishPort=127.0.0.1:9050:9050/udp'

case_run bare-ports-are-all-interfaces error 'all interfaces' '[Container]
Image=x
PublishPort=61400:80'

case_run ipv6-loopback-is-not-v4 error 'must be 127.0.0.1' '[Container]
Image=x
PublishPort=[::1]:61400:80'

case_run lan-ip error 'must be 127.0.0.1' '[Container]
Image=x
PublishPort=192.168.1.5:61399:80'

case_run project-range error 'project range 61400-61499' '[Container]
Image=x
PublishPort=127.0.0.1:61400:80'

case_run random-host-port error 'no explicit host port' '[Container]
Image=x
PublishPort=8080'

case_run host-network-warns-without-failing ok 'Network=host' '[Container]
Image=x
Network=host'

case_run host-network-with-publish error 'Network=host together with PublishPort' '[Container]
Image=x
Network=host
PublishPort=127.0.0.1:61386:3900'

echo "quadlet-port tests: ${pass} passed, ${fail} failed."
(( fail == 0 ))
