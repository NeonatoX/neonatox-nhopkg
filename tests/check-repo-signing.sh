#!/bin/bash
# nhopkg-repos signing: create and update a repository with real signatures.
#
# The tool under test and the crypto library are the generated ones. GPG is a
# logging stand-in so the test can see the exact arguments, reproduce the
# "overwrite?" prompt and simulate a keyring with no usable key, without
# needing a real secret key.
#
# Usage: check-repo-signing.sh
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

command -v timeout >/dev/null 2>&1 || die "this test needs timeout (coreutils)"

clean_workspace
ensure_build
setup_tool clean
setup_signing_crypto clean
"${TESTS_DIR}/make-packages.sh" >/dev/null

FAKEBIN="${TOOLDIR}/fakebin-sign"
CONF="${WORK}/signing.conf"

write_fake_gpg() {
	mkdir -p "${FAKEBIN}"
	cat > "${FAKEBIN}/gpg" <<'FAKE'
#!/bin/bash
# Stand-in for gpg: logs every call, writes a signature carrying the SHA256 of
# the signed data, and can simulate a missing key or the overwrite prompt.
set -u
args=("$@")
printf '%s\n' "${args[*]}" >> "${FAKE_GPG_LOG:-/dev/null}"
mode="${FAKE_GPG_MODE:-ok}"
seq_file="${FAKE_GPG_SEQ_FILE:-/dev/null}"
op="" key="" output="" sig="" file=""
i=0
while (( i < ${#args[@]} )); do
	case "${args[i]}" in
		--default-key)      key="${args[i+1]:-}"; i=$((i + 2)) ;;
		--output)           output="${args[i+1]:-}"; i=$((i + 2)) ;;
		--passphrase-file)  i=$((i + 2)) ;;
		--pinentry-mode)    i=$((i + 2)) ;;
		--homedir)          i=$((i + 2)) ;;
		--verify)           op=verify; sig="${args[i+1]:-}"; i=$((i + 2)) ;;
		--list-secret-keys) op=list-secret; i=$((i + 1)) ;;
		--detach-sign)      op=sign; i=$((i + 1)) ;;
		--import)           op=import; i=$((i + 1)) ;;
		--gen-key)          op=gen; i=$((i + 1)) ;;
		--export)           op=export; i=$((i + 1)) ;;
		--list-keys)        op=list-public; i=$((i + 1)) ;;
		--delete-keys)      op=delete; i=$((i + 1)) ;;
		--*)                i=$((i + 1)) ;;
		*)                  file="${args[i]}"; i=$((i + 1)) ;;
	esac
done

case "${op}" in
	list-secret)
		[[ "${mode}" == "nokey" ]] && { printf 'gpg: no secret key\n' >&2; exit 1; }
		printf 'sec:u:4096:1:TESTKEY:0:::::\n'
		exit 0
		;;
	sign)
		[[ "${mode}" == "nokey" ]] && { printf 'gpg: no secret key\n' >&2; exit 1; }
		has_batch=0 has_yes=0
		for arg in "${args[@]}"; do
			case "${arg}" in
				--batch) has_batch=1 ;;
				--yes)   has_yes=1 ;;
			esac
		done
		# In "prompt" mode reproduce only the overwrite question; the
		# interactive mutant has no --batch but is meant to expose that
		# prompt, not to hide it behind a passphrase read.
		if [[ ${has_batch} -eq 0 && "${mode}" != "prompt" ]]; then
			printf 'gpg: waiting for a passphrase on pinentry\n' >&2
			read -r answer || exit 1
		fi
		out="${output:-${file}.asc}"
		if [[ ${has_yes} -eq 0 ]] && { [[ -e "${out}" ]] || [[ "${mode}" == "prompt" ]]; }; then
			# The defective code redirects gpg's stderr to /dev/null, so the
			# question is invisible to the caller. Record it separately: the
			# test can then prove the prompt really happened.
			printf 'File exists. Overwrite? (y/N) %s\n' "${out}" \
				>> "${FAKE_GPG_PROMPT_LOG:-/dev/null}"
			printf 'File exists. Overwrite? (y/N) ' >&2
			read -r answer || exit 1
			case "${answer,,}" in y|s) : ;; *) exit 1 ;; esac
		fi
		[[ -f "${file}" ]] || { printf 'gpg: input not found\n' >&2; exit 1; }
		seq=0
		[[ -f "${seq_file}" ]] && read -r seq < "${seq_file}" || true
		seq=$((seq + 1))
		printf '%s\n' "${seq}" > "${seq_file}"
		hash=$(sha256sum "${file}" | awk '{print $1}')
		printf 'SIGN:%s:%s:%s\n' "${hash}" "${seq}" "$(basename "${file}")" > "${out}"
		exit 0
		;;
	verify)
		[[ -f "${sig}" && -f "${file}" ]] || exit 1
		hash=$(sha256sum "${file}" | awk '{print $1}')
		grep -q "^SIGN:${hash}:" "${sig}"
		exit $?
		;;
	*)
		exit 0
		;;
esac
FAKE
	chmod +x "${FAKEBIN}/gpg"
}

prepare_signing_env() {
	write_fake_gpg
	export PATH="${FAKEBIN}:${PATH}"
	export NHOPKG_CONF="${CONF}"
	export FAKE_GPG_LOG="${LOGS}/gpg.log"
	export FAKE_GPG_PROMPT_LOG="${LOGS}/gpg-prompts.log"
	export FAKE_GPG_SEQ_FILE="${WORK}/gpg.seq"
}

mkdir -p "${WORK}/keyring" "$(dirname "${FAKE_GPG_SEQ_FILE:-${WORK}/gpg.seq}")"
: > "${WORK}/keyring/pubring.kbx"
printf 'test-passphrase\n' > "${WORK}/passphrase"

cp "${BUILDDIR}/src/nhopkg.conf" "${CONF}" || die "cannot copy the generated config"
cat >> "${CONF}" <<EOF

# --- signing test overrides ---
NHOPKG_SIGN_PACKAGES=yes
NHOPKG_SIGN_REPO_METADATA=yes
NHOPKG_SIGN_KEY=test-key@example.com
NHOPKG_SIGN_PASSPHRASE_FILE="${WORK}/passphrase"
NHOPKG_VERIFY_SIGNATURE=yes
NHOPKG_REQUIRE_SIGNATURE=no
NHOPKG_VERIFY_REPO_METADATA=yes
NHOPKG_REQUIRE_SIGNED_METADATA=yes
NHOPKG_TRUSTED_KEYS_DIR="${WORK}/keyring"
EOF
prepare_signing_env

META=(content.db.zst core.files.tar.zst core.packages.tar.zst lastsync)

run_add() { # run_add <repo-dir> <gpg-mode> <package>...
	local repo="$1" mode="$2"; shift 2
	mkdir -p "${repo}"
	: > "${FAKE_GPG_LOG}"
	: > "${FAKE_GPG_PROMPT_LOG}"
	( cd "${PKGDIR}" && FAKE_GPG_MODE="${mode}" timeout 60 \
		"${TOOLDIR}/nhopkg-repos" -o "${repo}" -A "$@" </dev/null 2>&1 )
}

nho_data_hash() { tar xfO "$1" data.tar.zst 2>/dev/null | sha256sum | awk '{print $1}'; }
sig_matches() { grep -q "^SIGN:$2:" <<<"$1"; }

verify_signature() { # <data> <signature>
	bash -c '
		source "$1" || exit 1
		crypto_verify_file "$2" "$3" "$4"
	' bash "${BUILDDIR}/src/libnhopkg_crypto" "$1" "$2" "${WORK}/keyring"
}

sign_calls() { grep -c -- '--detach-sign' "${FAKE_GPG_LOG}" 2>/dev/null || true; }

# ---------------------------------------------------------------------------
head1 "a first batch is really signed"
# ---------------------------------------------------------------------------

R="${REPOS}/signing"
out=$(run_add "${R}" ok \
	alpha-1.0-n27.linux-x86_64.nho \
	beta-2.0-n27.linux-x86_64.nho \
	"epsilon 1.0-n27.linux-x86_64.nho"); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-add.log"

assert_status 0 "${rc}" "exit 0"
assert_contains "${out}" "3 added, 0 skipped, 0 failed" "the batch is published"
assert_contains "${out}" "   - Signed." "packages are reported as signed"
assert_contains "${out}" "Repository metadata signed (4 files)." "four metadata files are signed"
assert_missing "${out}" "Overwrite?" "gpg never prompts"
assert_eq 0 "$(wc -l < "${FAKE_GPG_PROMPT_LOG}")" "gpg never asks to overwrite an .asc"
assert_missing "${out}" "published without a signature" "nothing is published unsigned"

for pkg in "${R}"/extra/*.nho; do
	assert_eq "644" "$(stat -c %a "${pkg}")" \
		"$(basename "${pkg}") is published world-readable"
	assert_eq "644" "$(stat -c %a "${PKGDIR}/$(basename "${pkg}")")" \
		"$(basename "${pkg}") is left world-readable in PKGDIR"
	assert_contains "$(tar tf "${pkg}" 2>/dev/null)" "signature.gpg" \
		"$(basename "${pkg}") carries a signature"
	hash=$(nho_data_hash "${pkg}")
	if sig_matches "$(tar xfO "${pkg}" signature.gpg 2>/dev/null)" "${hash}"; then
		ok "$(basename "${pkg}") signature matches its payload"
	else
		bad "$(basename "${pkg}") signature matches its payload"
	fi
done

V="${WORK}/verify-one"
mkdir -p "${V}"
tar xf "${R}/extra/alpha-1.0-n27.linux-x86_64.nho" -C "${V}" data.tar.zst signature.gpg
if verify_signature "${V}/data.tar.zst" "${V}/signature.gpg"; then
	ok "the real crypto library verifies a published package signature"
else
	bad "the real crypto library verifies a published package signature"
fi

for meta in "${META[@]}"; do
	assert_file "${R}/extra/${meta}.asc" "${meta}.asc was created"
	hash=$(sha256sum "${R}/extra/${meta}" | awk '{print $1}')
	if sig_matches "$(cat "${R}/extra/${meta}.asc")" "${hash}"; then
		ok "${meta}.asc matches the published metadata"
	else
		bad "${meta}.asc matches the published metadata"
	fi
	if verify_signature "${R}/extra/${meta}" "${R}/extra/${meta}.asc"; then
		ok "the real crypto library verifies ${meta}.asc"
	else
		bad "the real crypto library verifies ${meta}.asc"
	fi
done

gpglog=$(cat "${FAKE_GPG_LOG}")
assert_contains "${gpglog}" "--batch" "gpg runs in batch mode"
assert_contains "${gpglog}" "--yes" "gpg may replace an existing .asc"
assert_contains "${gpglog}" "--no-tty" "gpg never waits on a tty"
assert_contains "${gpglog}" "--pinentry-mode loopback" "the passphrase is not read from a prompt"
assert_contains "${gpglog}" "--passphrase-file ${WORK}/passphrase" "the configured passphrase file is passed"
assert_eq 7 "$(sign_calls)" "three packages and four metadata files were signed"

# ---------------------------------------------------------------------------
head1 "updates do not re-sign signed packages or prompt for existing .asc"
# ---------------------------------------------------------------------------

SIGNED_INPUT="${WORK}/signed-input/alpha-1.0-n27.linux-x86_64.nho"
mkdir -p "$(dirname "${SIGNED_INPUT}")"
cp "${R}/extra/alpha-1.0-n27.linux-x86_64.nho" "${SIGNED_INPUT}"

U="${REPOS}/update"
out=$(run_add "${U}" ok "${SIGNED_INPUT}" alpha-devel-1.0-n27.linux-x86_64.nho); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-update-first.log"
assert_status 0 "${rc}" "the first update exits 0"
assert_contains "${out}" "Already signed." "an incoming signed package is left alone"
assert_eq 5 "$(sign_calls)" "only the new package and four metadata files were signed"

before=$(cat "${FAKE_GPG_SEQ_FILE}")
out=$(run_add "${U}" ok "${SIGNED_INPUT}"); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-update-second.log"
assert_status 0 "${rc}" "the second update exits 0"
assert_contains "${out}" "Already signed." "the signed package is still left alone"
assert_contains "${out}" "Repository metadata signed (4 files)." "metadata is re-signed"
assert_eq 0 "$(wc -l < "${FAKE_GPG_PROMPT_LOG}")" \
	"existing .asc files are replaced without asking"
assert_eq 4 "$(sign_calls)" "no package signature was redone"
after=$(cat "${FAKE_GPG_SEQ_FILE}")
[[ "${after}" -gt "${before}" ]] && ok "the .asc files were regenerated on update" ||
	bad "the .asc files were regenerated on update"

for meta in "${META[@]}"; do
	assert_file "${U}/extra/${meta}.asc" "${meta}.asc survives the update"
	hash=$(sha256sum "${U}/extra/${meta}" | awk '{print $1}')
	if sig_matches "$(cat "${U}/extra/${meta}.asc")" "${hash}"; then
		ok "${meta}.asc still matches the updated metadata"
	else
		bad "${meta}.asc still matches the updated metadata"
	fi
done
on_disk=$(ids_on_disk "${U}/extra")
indexed=$(packages_index "${U}/extra")
for id in ${on_disk}; do
	assert_in_list "${indexed}" "${id}" "updated index covers ${id}"
done

# ---------------------------------------------------------------------------
head1 "without a usable key: warn, publish, and leave no stale signatures"
# ---------------------------------------------------------------------------

out=$(run_add "${U}" nokey zeta-1.0-1-n27.linux-x86_64.nho); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-nokey.log"
assert_status 0 "${rc}" "publishing without a signature still exits 0"
assert_contains "${out}" "unable to sign zeta-1.0-1; publishing without signature" \
	"the warning names the package that could not be signed"
assert_contains "${out}" "no usable GPG key" "the reason is visible"
assert_contains "${out}" "1 package(s) published without a signature" "the summary counts it"
assert_contains "${out}" "metadata published without a complete signature set" \
	"the incomplete metadata signing is reported"
assert_missing "${out}" "   - Signed." "no signature is claimed"
assert_eq 0 "$(wc -l < "${FAKE_GPG_PROMPT_LOG}")" "nothing waits for an answer"
assert_eq 0 "$(sign_calls)" "no signing is attempted without a key"
assert_file "${U}/extra/zeta-1.0-1-n27.linux-x86_64.nho" "the package is published anyway"
assert_missing "$(tar tf "${U}/extra/zeta-1.0-1-n27.linux-x86_64.nho" 2>/dev/null)" \
	"signature.gpg" "it has no signature"
for meta in "${META[@]}"; do
	assert_no_file "${U}/extra/${meta}.asc" "stale ${meta}.asc is removed"
done

# ---------------------------------------------------------------------------
head1 "the mutants reproduce the fixed defects"
# ---------------------------------------------------------------------------

# The successful runs signed the inputs in PKGDIR in place, so start the
# mutant section with fresh unsigned packages.
"${TESTS_DIR}/make-packages.sh" >/dev/null
setup_signing_crypto pre-sign-interactive
M1="${REPOS}/mutant-interactive"
out=$(run_add "${M1}" prompt alpha-1.0-n27.linux-x86_64.nho); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-mutant-interactive.log"
assert_contains "$(cat "${FAKE_GPG_PROMPT_LOG}")" "Overwrite?" \
	"without --yes the old prompt reappears (even though stderr was hidden)"
for meta in "${META[@]}"; do
	assert_no_file "${M1}/extra/${meta}.asc" "the prompted ${meta}.asc is not created"
done
setup_signing_crypto clean

setup_tool pre-sign-resign
prepare_signing_env
setup_signing_crypto clean
M2="${REPOS}/mutant-resign"
out=$(run_add "${M2}" ok "${SIGNED_INPUT}"); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-mutant-resign.log"
assert_missing "${out}" "Already signed." "the old detection misses the signature in the .nho"
assert_eq 5 "$(sign_calls)" "the already signed package is signed again"

setup_tool pre-sign-silent
prepare_signing_env
setup_signing_crypto clean
"${TESTS_DIR}/make-packages.sh" >/dev/null
M3="${REPOS}/mutant-silent"
out=$(run_add "${M3}" nokey beta-2.0-n27.linux-x86_64.nho); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-mutant-silent.log"
assert_contains "${out}" "   - Signed." "the old code claims a signature that was never made"
assert_missing "${out}" "unable to sign" "the old code gives no warning"
assert_missing "${out}" "published without a signature" "the old code reports no unsigned package"

# ---------------------------------------------------------------------------
head1 "signed packages are published 0644, not mktemp's 0600"
# ---------------------------------------------------------------------------

# Without both chmod lines, the repacked source and the published copy keep
# the 0600 mode of mktemp/cp. The mutant reproduces that exactly.
setup_tool pre-sign-mode-600
prepare_signing_env
setup_signing_crypto clean
"${TESTS_DIR}/make-packages.sh" >/dev/null
M4="${REPOS}/mutant-mode"
out=$(run_add "${M4}" ok alpha-1.0-n27.linux-x86_64.nho); rc=$?
printf '%s\n' "${out}" > "${LOGS}/sign-mutant-mode.log"
assert_status 0 "${rc}" "the mutant still signs and publishes the package"
assert_eq "600" "$(stat -c %a "${PKGDIR}/alpha-1.0-n27.linux-x86_64.nho")" \
	"without the fix the repacked source is 0600 (this is the bug)"
assert_eq "600" "$(stat -c %a "${M4}/extra/alpha-1.0-n27.linux-x86_64.nho")" \
	"without the fix the published package is 0600 (this is the bug)"

exit "$(t_summary)"
