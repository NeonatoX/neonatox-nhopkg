#!/bin/bash
# The # Backup: nhoid field preserves user-modified config files across an
# upgrade.
#
# backup_config_files() reads the Backup list from the package's nhoid and
# copies the named system files into a hidden staging dir inside NHOPKG_TMPDIR.
# bin_install_restore_config() puts them back after the new package is
# extracted. The new package ships the default config; the user's version must
# survive.
#
# The two functions are taken verbatim out of the generated nhopkg and run in a
# sandbox with a fake INSTALL_ROOT, the same way check-splits-scale.sh isolates
# a piece of the client.

set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

clean_workspace
ensure_build

TOOL_SRC="${BUILDDIR}/src/nhopkg"
[[ -f "${TOOL_SRC}" ]] || die "not found: ${TOOL_SRC} (run meson setup first)"

# ---------------------------------------------------------------------------
# Extract the two functions under test, verbatim.
# ---------------------------------------------------------------------------
backup_funcs() { # <file>
	python3 - "$1" <<'PY'
import re, sys
src = open(sys.argv[1], encoding='utf-8').read()
out = []
for name in ('backup_config_files', 'bin_install_restore_config'):
    m = re.search(r'^' + re.escape(name) + r'\(\)\n\{.*?^\}', src, re.MULTILINE | re.DOTALL)
    if not m:
        print('NOT FOUND: ' + name)
        sys.exit(2)
    out.append(m.group(0))
print('\n\n'.join(out))
PY
}

FUNCS="$(backup_funcs "${TOOL_SRC}")" || die "could not extract backup functions from ${TOOL_SRC}
    If they moved or were renamed, update backup_funcs() in this test."
printf '%s\n' "${FUNCS}" | grep -q '^backup_config_files()' \
	|| die "backup_config_files() was not extracted from ${TOOL_SRC}"
printf '%s\n' "${FUNCS}" | grep -q '^bin_install_restore_config()' \
	|| die "bin_install_restore_config() was not extracted from ${TOOL_SRC}"

# ---------------------------------------------------------------------------
# Sandbox
# ---------------------------------------------------------------------------

# run_backup_cycle <label> <nhoid-backup-line-value> <setup-fn> <assert-fn>
# Sets up a fake root + nhoid, runs backup, lets the caller mutate the "system"
# files (simulating extraction of the new package's defaults), then restores.
run_backup_cycle() { # <setup-fn> <mutate-fn>
	local setup_fn="$1" mutate_fn="$2"
	SB="$(mktemp -d "${WORK}/backup.XXXXXX")"
	ROOT="${SB}/root"
	NHOPKG_TMPDIR="${SB}/pkg"
	USE_INSTALL_ROOT=yes
	INSTALL_ROOT="${ROOT}"
	mkdir -p "${ROOT}" "${NHOPKG_TMPDIR}"

	# Load the real functions into this shell.
	eval "${FUNCS}"

	"$setup_fn"
	backup_config_files
	"$mutate_fn"
	bin_install_restore_config
}

# ---------------------------------------------------------------------------
# 1. A single config file is preserved (baseline).
# ---------------------------------------------------------------------------
head1 "single Backup path is preserved"

setup_single() {
	mkdir -p "${ROOT}/etc"
	echo "user-modified" > "${ROOT}/etc/myapp.conf"
	printf '# Name:\tmyapp\n# Version:\t1.0\n# Release:\t1\n# Backup:\t/etc/myapp.conf\n' \
		> "${NHOPKG_TMPDIR}/nhoid"
}
mutate_single() {
	# New package ships its default config.
	echo "package-default" > "${ROOT}/etc/myapp.conf"
}
run_backup_cycle setup_single mutate_single
assert_eq "user-modified" "$(cat "${ROOT}/etc/myapp.conf")" \
	"user config survives backup + restore for a single path"

# ---------------------------------------------------------------------------
# 2. Multiple paths on one Backup line (documented format).
#    Docs: # Backup:	/etc/foo.conf /etc/foo.d/*
# ---------------------------------------------------------------------------
head1 "multiple Backup paths on one line are preserved"

setup_multi() {
	mkdir -p "${ROOT}/etc"
	echo "user-main" > "${ROOT}/etc/foo.conf"
	echo "user-extra" > "${ROOT}/etc/foo-extra.conf"
	printf '# Name:\tfoo\n# Version:\t1.0\n# Release:\t1\n# Backup:\t/etc/foo.conf /etc/foo-extra.conf\n' \
		> "${NHOPKG_TMPDIR}/nhoid"
}
mutate_multi() {
	echo "default-main" > "${ROOT}/etc/foo.conf"
	echo "default-extra" > "${ROOT}/etc/foo-extra.conf"
}
run_backup_cycle setup_multi mutate_multi
assert_eq "user-main" "$(cat "${ROOT}/etc/foo.conf")" \
	"first path on a multi-path Backup line is preserved"
assert_eq "user-extra" "$(cat "${ROOT}/etc/foo-extra.conf")" \
	"second path on a multi-path Backup line is preserved"

# ---------------------------------------------------------------------------
# 3. A glob pattern in Backup preserves matching files (documented format).
#    Docs: # Backup:	/etc/foo.conf /etc/foo.d/*
# ---------------------------------------------------------------------------
head1 "glob Backup pattern preserves matching files"

setup_glob() {
	mkdir -p "${ROOT}/etc/foo.d"
	echo "user-a" > "${ROOT}/etc/foo.d/a.conf"
	echo "user-b" > "${ROOT}/etc/foo.d/b.conf"
	printf '# Name:\tfoo\n# Version:\t1.0\n# Release:\t1\n# Backup:\t/etc/foo.d/*\n' \
		> "${NHOPKG_TMPDIR}/nhoid"
}
mutate_glob() {
	echo "default-a" > "${ROOT}/etc/foo.d/a.conf"
	echo "default-b" > "${ROOT}/etc/foo.d/b.conf"
}
run_backup_cycle setup_glob mutate_glob
assert_eq "user-a" "$(cat "${ROOT}/etc/foo.d/a.conf")" \
	"glob Backup preserves first matching file"
assert_eq "user-b" "$(cat "${ROOT}/etc/foo.d/b.conf")" \
	"glob Backup preserves second matching file"

exit "$(t_summary)"
