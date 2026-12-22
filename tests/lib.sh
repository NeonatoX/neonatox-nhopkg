#!/bin/bash
# Shared harness for the nhopkg test suite.
#
# The tests exercise the REAL generated tools from the build directory, with
# two things stubbed out because they are not what is under test:
#
#   - the root check, which would otherwise make every test need sudo;
#   - GPG, through a stub library that never has a key, so signing is a no-op
#     and signature verification always succeeds.
#
# Source it from a test and call setup_tool before running anything.
#
#   . "$(dirname "$0")/lib.sh"
#   ensure_build
#   setup_tool clean
#
# Environment:
#   NHOPKG_BUILDDIR     build directory      (default: <source>/builddir)
#   NHOPKG_TEST_TMPDIR  scratch space        (default: <builddir>/tests-tmp)
#   NHOPKG_TEST_NO_BUILD=1  do not touch the build, use it as it is

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"
BUILDDIR="${NHOPKG_BUILDDIR:-${SRC_ROOT}/builddir}"
WORK="${NHOPKG_TEST_TMPDIR:-${BUILDDIR}/tests-tmp}"
PKGDIR="${WORK}/packages"
HOSTILE_PKGDIR="${WORK}/hostile"
TOOLDIR="${WORK}/bin"
REPOS="${WORK}/repos"
LOGS="${WORK}/logs"

# The suite checks exit statuses on purpose, so -e is deliberately not set.
# Assertions report and count instead of aborting, so one failure does not
# hide the rest of the run.
set -uo pipefail

# Assertions match the English messages shipped in the .in sources. Gettext
# would otherwise translate them when the developer's shell is in another
# locale, making a correct build look broken.
export LANGUAGE=C LC_ALL=C LANG=C

die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

note() { printf '  ..   %s\n' "$*"; }
head1() { printf '\n== %s ==\n' "$*"; }

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

# meson generates the scripts with configure_file(), which runs at CONFIGURE
# time. "ninja" alone therefore does not pick up an edit to a .in file, and a
# test run against a stale binary reports a fix as if it did not work. That
# happened while writing this suite, so the staleness is checked here instead
# of being left to whoever runs the tests.
ensure_build() {
	[[ -d "${BUILDDIR}" ]] || die "no build directory at ${BUILDDIR}. Create it with:
    meson setup ${BUILDDIR} --prefix=/usr --sysconfdir=/etc -D binlocate=plocate"
	[[ "${NHOPKG_TEST_NO_BUILD:-0}" == "1" ]] && return 0

	command -v meson >/dev/null 2>&1 || die "meson not found in PATH"
	command -v ninja >/dev/null 2>&1 || die "ninja not found in PATH"

	local stale=0 src out
	for src in "${SRC_ROOT}"/src/*.in; do
		out="${BUILDDIR}/src/$(basename "${src}" .in)"
		if [[ ! -f "${out}" ]]; then
			stale=1
		elif [[ "${src}" -nt "${out}" ]]; then
			stale=1
		fi
	done
	if [[ ${stale} -eq 1 ]]; then
		note "sources are newer than the build, reconfiguring"
		meson setup "${BUILDDIR}" --reconfigure >/dev/null || die "meson setup failed"
	fi
	ninja -C "${BUILDDIR}" >/dev/null || die "ninja failed"
	# A source that was touched without changing its content leaves the output
	# older forever, because ninja rewrites nothing when the content already
	# matches, and the next run would reconfigure again every time. The build
	# has just confirmed the output corresponds to the source, so the
	# timestamps are aligned here to let the check converge.
	for src in "${SRC_ROOT}"/src/*.in; do
		out="${BUILDDIR}/src/$(basename "${src}" .in)"
		[[ -f "${out}" ]] && [[ "${src}" -nt "${out}" ]] && touch "${out}"
	done
	return 0
}

# ---------------------------------------------------------------------------
# Tools under test
# ---------------------------------------------------------------------------

write_crypto_stub() {
	mkdir -p "${TOOLDIR}"
	cat > "${TOOLDIR}/crypto_stub" <<'STUB'
crypto_init_keyring() { return 0; }
crypto_sign_package_ext() { return 1; }
crypto_sign_repo_metadata() { return 0; }
crypto_verify_incoming() { return 0; }
crypto_verify_signature() { return 0; }
STUB
}

# Copy the generated nhopkg-repos and turn the two root gates into no-ops.
# The sed patterns are literal lines of the source: if the source moves, this
# silently stops neutralising anything and the tests would fail for the wrong
# reason, so the substitution is verified.
neuter_root_check() {
	local src="${BUILDDIR}/src/nhopkg-repos"
	local dst="${TOOLDIR}/nhopkg-repos"
	[[ -f "${src}" ]] || die "not found: ${src}"
	sed -e 's#^\tcheck_if_root_uid$#\ttrue#' \
	    -e 's#^\t\[\[ "${UID}" != "0" \]\] \&\& { echo " \* Root privileges required." >\&2; exit 1; }$#\ttrue#' \
	    "${src}" > "${dst}" || die "could not generate ${dst}"
	grep -qxF "$(printf '\ttrue')" "${dst}" ||
		die "the root check in ${src} no longer matches the pattern in tests/lib.sh.
    The two gates it replaces have to be found again and this sed updated,
    otherwise every test below would fail asking for root."
	chmod +x "${dst}"
}

# Mutants let a test reproduce a defect that is already fixed, to prove the
# test would catch it. Each one edits a copy of a generated tool in place, so
# the markers are the exact lines of the source being mutated.
#
#   pre-fase1   restore the "name-*" purge globs, which unindexed every
#               package whose name merely started with the one being added
#   pre-fase2a  stop purging the index metadata of a retired version, leaving
#               the entry of a .nho that is no longer on disk
apply_mutant() {
	local mutant="$1" tool="${TOOLDIR}/nhopkg-repos"
	[[ -f "${tool}" ]] || die "call setup_tool's neuter step first"
	apply_mutant_to "${tool}" "${mutant}"
}

# apply_mutant_to <file> <mutant>
# The file has to be a copy under builddir/tests-tmp/, never a source file and
# never the generated tool inside the build directory.
apply_mutant_to() { # <file> <mutant>
	local tool="$1" mutant="$2"
	[[ -f "${tool}" ]] || die "not found: ${tool}"
	python3 - "${tool}" "${mutant}" <<'PY'
import io, sys

path, mutant = sys.argv[1], sys.argv[2]
s = io.open(path, encoding="utf-8").read()

MUTANTS = {
    "pre-fase1": [
        ('\t\t\trm -f "$tmpbuild/$full" "$tmpbuild/$pkgname-$pkgversion" \\\n'
         '\t\t\t\t"$tmpbuild/$pkgname"',
         '\t\t\trm -f "$tmpbuild/$pkgname"-* "$tmpbuild/$pkgname"'),
        ('\t\t\trm -f "$tmpfiles/$(basename "$newfile")"',
         '\t\t\tname=$(basename "$newfile")\n'
         '\t\t\tpkgbase=$(echo "$name" | sed \'s/-[^-]*-[^-]*$//\')\n'
         '\t\t\trm -f "$tmpfiles/$pkgbase"-*'),
    ],
    "pre-fase2a": [
        ('>> "$NHOPKG_TMPDIR/$repo/retired"',
         '> /dev/null  # mutant: retirement leaves the metadata behind'),
    ],
    # A corrupt .nho yields the id "--" from awk. Without the leading-dash
    # guard and the "--" before the grep pattern, grep reads stdin instead of
    # the index and the run sits there waiting for an answer.
    "pre-grep-no-ddash": [
        ('\t\t\tif [[ -z "${_nh_chk_id}" || "${_nh_chk_id}" == -* ]]; then',
         '\t\t\tif [[ -z "${_nh_chk_id}" || "${_nh_chk_id}" == "-" ]]; then'),
        ('\t\t\tgrep -qxF -- "${_nh_chk_id}" "${_nh_chk_dir}/packages" || {',
         '\t\t\tgrep -qxF "${_nh_chk_id}" "${_nh_chk_dir}/packages" || {'),
        ('\t\t\t\tgrep -qxF -- "${_nh_chk_id}" "${_nh_chk_dir}/files" || {',
         '\t\t\t\tgrep -qxF "${_nh_chk_id}" "${_nh_chk_dir}/files" || {'),
    ],
    # mktemp made the repacked .nho 0600 and mv kept that mode. The second
    # marker removes the safety net that normalises an already signed source
    # when it is copied into the repository.
    "pre-sign-mode-600": [
        ('\tchmod 0644 "${tmp}" || { rm -f "${tmp}"; return 1; }',
         '\t:  # mutant: mktemp 0600 survives the mv'),
        ('\t\tif ! chmod 0644 "${repodir}/$(basename "${pkgpath}")"; then\n'
         '\t\t\techog " * Unable to set permissions on $(basename "${pkgpath}")." >&2\n'
         '\t\t\t_nh_repo_skip "$pkgpath" "chmod failed" "fail"\n'
         '\t\t\tcontinue\n'
         '\t\tfi\n',
         '\t\t:  # mutant: the published .nho keeps the copied 0600 mode\n'),
    ],
    # The three below are in src/nhopkg.in, the client's build path.
    #
    # "tar -C dir cp --files-from=..." relies on the old-style bundling of -c
    # and -p, which is only parsed when the first argument is not an option.
    # With -C in front, GNU tar and BusyBox tar read it as "no operation
    # letter" and fail, and the pipeline still exits 0 because that is zstd,
    # so the build shipped a data.tar.zst that was valid and empty.
    "pre-explicit-tar-opts": [
        ('tar -C "${NHOPACKAGING}" -c -p --files-from=',
         'tar -C "${NHOPACKAGING}" cp --files-from='),
        ('tar -c -p --files-from=',
         'tar cp --files-from='),
    ],
    # The two defects of the split packages, both in src/nhopkg.in.
    #
    # The hook was extracted with "sed -n '/^npostinstall_dev() {/,/^}/p'" piped
    # into an unanchored global "s|_dev||g", whose purpose was to rename the
    # header. It renamed the body as well, so a hook that installed
    # "foo_dev.conf" shipped a hook that installed "foo.conf": the package
    # built, signed and published, and broke on install.
    "pre-split-hook-mangling": [
        ('\tnhoid_extract_function "${INSTALL_SPECIFIC}" "npostinstall" "${NHOPKG_TMPDIR}/.nhoid" >> "${NHOPKG_TMPDIR}/nhoid"',
         '\tsed -n "/^${INSTALL_SPECIFIC}() {/,/^}/p" "${NHOPKG_TMPDIR}/.nhoid" | sed "s|_${part}||g" >> "${NHOPKG_TMPDIR}/nhoid"'),
    ],
    # Every per-part field was found with a grep whose pattern interpolated the
    # part name raw, so a part holding a regex metacharacter matched foreign
    # fields. "Group_foo.bar:" also matches "Group_fooXbar:", and the match
    # that comes first in the nhoid wins, so the split shipped with the wrong
    # group without a word of warning.
    "pre-split-field-regex": [
        ('\tnhoid_copy_split_field "Group" "" "${part}" "${NHOPKG_TMPDIR}/.nhoid" >> "${NHOPKG_TMPDIR}/nhoid" 2>/dev/null || true',
         '\tgrep "^# Group${part:+_${part}}:" "${NHOPKG_TMPDIR}/.nhoid" | sed "s/^# Group${part:+_${part}}:# Group:/" >> "${NHOPKG_TMPDIR}/nhoid" 2>/dev/null || true'),
    ],
    # The installed check of a split package, in src/nhopkg.in. The split loop
    # runs check_package_conflicts() first, and that reads the split nhoid with
    # get_basic_data(), which leaves the global $pkgname as the split name.
    # Without the reload of the source metadata, check_if_installed_package()
    # asks for "<base>-<part>-<part>", misses the installed file and returns
    # without checking anything: no prompt, no config backup, no removal.
    "pre-split-installed-name": [
        ('\t\t\t\t\t# dep_check_conflicts() reads the split nhoid through\n'
         '\t\t\t\t\t# get_basic_data(), which overwrites the global $pkgname\n'
         '\t\t\t\t\t# with the split name. Reload the source metadata so the\n'
         '\t\t\t\t\t# lookup uses "<base>-<part>": otherwise it asks for\n'
         '\t\t\t\t\t# "<base>-<part>-<part>", misses the installed file and\n'
         '\t\t\t\t\t# returns without checking anything. The split nhoid stays\n'
         '\t\t\t\t\t# in place because backup_config_files() reads its Backup.\n'
         '\t\t\t\t\tget_basic_data "${NHOPKG_TMPDIR}/.nhoid"\n',
         '\t\t\t\t\t:  # mutant: the base metadata is not reloaded\n'),
    ],
    # The guard that came with the fix above: read tar's own exit status and
    # refuse to keep an empty archive, so this cannot fail silently again.
    "pre-compress-guard": [
        ('\t\t_tar_status=${PIPESTATUS[0]}\n'
         '\t\tif (( _tar_status != 0 )) || [[ ! -s "${_pkg_data}" ]]; then\n'
         '\t\t\techog " *** Unable to compress the package files (tar exit ${_tar_status})." >&2\n'
         '\t\t\techog " *** Refusing to build an empty package." >&2\n'
         '\t\t\trm -f "${_pkg_data}"\n'
         '\t\t\tcleanup_tmp_dir\n'
         '\t\t\texit 1\n'
         '\t\tfi\n',
         '\t\t:  # mutant: no guard, an empty archive goes unnoticed\n'),
    ],
    # The split flows in src/nhopkg.in searched the files themselves and then
    # called build_make_binary_package(), which searches again. installed.log
    # is opened with >>, so every path landed in it twice: duplicate members
    # in data.tar.zst and an Installed-Size counted double. It showed up in
    # every split, packaging or not.
    "pre-split-double-search": [
        ('\t\t\t\t\t# Create the binary package for this part.\n'
         '\t\t\t\t\t# This searches the installed files for this part itself:\n'
         '\t\t\t\t\t# calling build_search_for_files here too would append a\n'
         '\t\t\t\t\t# second copy of every path to installed.log (it opens it\n'
         '\t\t\t\t\t# with >>), duplicating the entries in data.tar.zst and\n'
         '\t\t\t\t\t# doubling the Installed-Size of every split.\n'
         '\t\t\t\t\tbuild_make_binary_package "${part}"',
         '\t\t\t\t\t# Search files for this part\n'
         '\t\t\t\t\tbuild_search_for_files "${part}"\n\n'
         '\t\t\t\t\t# Create the binary package for this part\n'
         '\t\t\t\t\tbuild_make_binary_package "${part}"'),
    ],
    # The four guards that keep --packaging from touching the live system.
    # Each one is the packaging guard put back to the code it replaced, so the
    # test can state the damage each guard prevents as a run that reproduces
    # it. The first, third and fourth live in the two tools; the second is the
    # dependency call site in src/nhopkg.in, which has it twice (build and
    # super-build) and str.replace() takes care of both.
    "pre-packaging-keep-installed": [
        ('\tif [[ "${NHOPKG_PACKAGING}" = "yes" ]]; then\n'
         '\t\techog " * ${PKG_DISPLAY_NAME} is installed; packaging leaves it untouched."\n'
         "\t\techog \"   Install the new .nho with 'nhopkg -i', or build without --packaging.\"\n"
         '\t\treturn 0\n'
         '\tfi\n',
         '\t:  # mutant: packaging uninstalls the package it finds installed\n'),
    ],
    "pre-packaging-install-deps": [
        ('\t\t\t\tif [[ "${NHOPKG_PACKAGING}" = "yes" ]]; then\n'
         '\t\t\t\t\tdep_packaging_stop_if_missing || { cleanup_tmp_dir; exit 1; }\n'
         '\t\t\t\telse\n'
         '\t\t\t\t\tdep_install_queue "yes" "all"\n'
         '\t\t\t\tfi\n',
         '\t\t\t\tdep_install_queue "yes" "all"\n'),
    ],
    "pre-packaging-shooter": [
        ('\tif [[ "${NHOPKG_PACKAGING}" = "yes" ]]; then\n'
         '\t\techog " * Packaging mode leaves this system\'s caches untouched (schemas, icons, mime, ldconfig)."\n'
         "\t\techog \"   Run 'nhopkg -x' after installing the package.\"\n"
         '\t\treturn 0\n'
         '\tfi\n',
         '\t:  # mutant: packaging refreshes the caches of this system\n'),
    ],
    "pre-packaging-updatedb": [
        ('\t# Skip in packaging mode: don\'t update the live locate database\n'
         '\tif [[ "${NHOPKG_PACKAGING}" = "yes" ]]; then\n'
         '\t\techog " * Packaging mode does not update the locate database."\n'
         "\t\techog \"   Run 'nhopkg -u' when you want it refreshed.\"\n"
         '\t\treturn 0\n'
         '\tfi\n',
         '\t:  # mutant: packaging rewrites the locate database\n'),
    ],
    # The self-provide hook in src/libnhopkg_udepsys.in. Without it a runtime
    # Dep(post) on a split built in the same run is not seen, the repos are
    # searched instead, and the build aborts with "dependency resolution
    # failed" even though the split is about to be built.
    "pre-self-provide": [
        ('\t# Self-provided: a split built later in this same run satisfies the dep.\n'
         '\t# Only runtime deps: a BuildDep needs real files during nbuild().\n'
         '\tif [[ "$dep_type" = "required" || "$dep_type" = "optional" ]]; then\n'
         '\t\tif _dep_find_in_self_splits "$name" "$op" "$version"; then\n'
         '\t\t\tDEP_RESOLVED_CACHE[$spec]="self"\n'
         '\t\t\tDEP_REPO_CACHE[$spec]="self-split"\n'
         '\t\t\t[[ "$silent" != "yes" ]] && echog "   - ${spec}: (self-provided by split)"\n'
         '\t\t\treturn 0\n'
         '\t\tfi\n'
         '\tfi\n',
         '\t:  # mutant: no self-provide hook\n'),
    ],
    # check_if_running() in src/nhopkg.in. /var/lock is usually a symlink to
    # /run/lock, and `mkdir -p` does not create the parents of a symlink
    # target. Inside a chroot /run may not exist at all, so the lock directory
    # could not be created and nhopkg refused to start.
    "pre-dangling-lock": [
        ('\tlocal _lockdir _locktarget _link _hops\n'
         '\t_lockdir="$(dirname "${NHOPKG_LOCKFILE}")"\n'
         '\t# /var/lock suele ser un enlace a /run/lock. En un chroot /run puede no\n'
         '\t# existir y `mkdir -p` no crea los padres del *destino* de un enlace\n'
         '\t# colgante, así que se resuelve el enlace y se crea el destino real.\n'
         '\tif ! mkdir -p "${_lockdir}" 2>/dev/null; then\n'
         '\t\t_locktarget="${_lockdir}"\n'
         '\t\t_hops=0\n'
         '\t\twhile [[ -L "${_locktarget}" ]]; do\n'
         '\t\t\t_hops=$((_hops + 1))\n'
         '\t\t\t[[ ${_hops} -le 10 ]] || break\n'
         '\t\t\t_link="$(readlink "${_locktarget}" 2>/dev/null)" || break\n'
         '\t\t\tcase "${_link}" in\n'
         '\t\t\t\t/*) _locktarget="${_link}" ;;\n'
         '\t\t\t\t*)  _locktarget="$(dirname "${_locktarget}")/${_link}" ;;\n'
         '\t\t\tesac\n'
         '\t\tdone\n'
         '\t\tif ! mkdir -p "${_locktarget}" 2>/dev/null; then\n'
         '\t\t\techog " * Cannot create lock directory: ${_lockdir}" >&2\n'
         '\t\t\texit 1\n'
         '\t\tfi\n'
         '\tfi\n',
         '\tif ! mkdir -p "$(dirname "${NHOPKG_LOCKFILE}")"; then\n'
         '\t\techog " * Cannot create lock directory: $(dirname "${NHOPKG_LOCKFILE}")" >&2\n'
         '\t\texit 1\n'
         '\tfi\n'),
    ],
    # The capture of a build, in src/nhopkg.in. build_package_install() stamps
    # a marker before running ninstall(), and build_search_for_files() lists
    # what find reports as newer than that marker. Touch it again afterwards
    # and nothing is newer than it any more, so every file the recipe installed
    # is missed: data.tar.zst is not even created and the build reports
    # "Nhopkg can't install any file from this package". It broke the base
    # package and every split alike, because they share the function.
    "pre-preinstall-after-install": [
        ('\tfi\n'
         '}\n'
         '## check_build_package_install(). Checks if install step is all Ok.\n',
         '\tfi\n'
         '\t# mutant: the marker is touched again after the install, so find has\n'
         '\t# nothing newer than it and captures no file at all.\n'
         '\ttouch "${NHOPKG_TMPDIR}/.nho-preinstall${part:+-}${part}"\n'
         '}\n'
         '## check_build_package_install(). Checks if install step is all Ok.\n'),
    ],
    # The other half of the same capture: the marker is compared with -cnewer,
    # the inode change time, because cp -p / install -p / rsync -a / tar -x
    # preserve the modification time. -newer reads mtime instead and drops
    # every file that arrived with its timestamp preserved, so a recipe that
    # installs with "cp -p" ships without them.
    "pre-newer-not-cnewer": [
        ('-cnewer "$ref"', '-newer "$ref"'),
        ('stat -c %Z', 'stat -c %Y'),
    ],
    # The third defect: the NoUpgrade and existence filters edit the capture log
    # in place with an unanchored "sed -e \"s@^<path>@@\"", so a captured path
    # that is a prefix of another (libdemo.so.0 against libdemo.so.0.15.0, as
    # libtool produces) is clipped into a relative fragment (".0.15.0") and the
    # subsequent empty-line removal leaves fragments that tar cannot archive.
    "pre-prefix-clip": [
        ('\t\tif grep -qF -- "${noupgrade}" "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" 2>/dev/null; then\n'
         '\t\t\tlocal __np_tmp\n'
         '\t\t\t__np_tmp="$(mktemp -t nhopkg.XXXXXX 2>/dev/null || echo "/tmp/nhopkg.${$}")"\n'
         '\t\t\tgrep -vF -- "${noupgrade}" "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" > "$__np_tmp" 2>/dev/null || true\n'
         '\t\t\tcat "$__np_tmp" > "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log"\n'
         '\t\t\trm -f "$__np_tmp"\n'
         '\t\tfi',
         '\t\tif grep -- "${noupgrade}" "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" &>/dev/null; then\n'
         '\t\t\tlocal __np_tmp\n'
         '\t\t\t__np_tmp="$(mktemp -t nhopkg.XXXXXX 2>/dev/null || echo "/tmp/nhopkg.${$}")"\n'
         '\t\t\tgrep -- "${noupgrade}" "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" > "$__np_tmp" || true\n'
         '\t\t\twhile IFS= read -r noupgrade2; do\n'
         '\t\t\t\tsed -e "s@^${noupgrade2}@@" -i "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" 2> /dev/null || true\n'
         '\t\t\t\tsed -e \'/^$/d\' -i "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" 2> /dev/null || true\n'
         '\t\t\tdone < "$__np_tmp"\n'
         '\t\t\trm -f "$__np_tmp"\n'
         '\t\tfi'),
        ('\t\t\t# Record the path; the log is rewritten once, after the loop.\n'
         '\t\t\t# Stripping each path from the log in place with sed\n'
         '\t\t\t# ("s@^<path>@@") was unsafe for the same reason as above: it is\n'
         '\t\t\t# not end-anchored, so ".0" also cut ".0.15.0" down to ".15.0",\n'
         '\t\t\t# and the loop reads a snapshot taken before, so the garbage it\n'
         '\t\t\t# created was never revisited.\n'
         '\t\t\tprintf \'%s\\n\' "${casefile}" >> "$__np_missing"',
         '\t\t\t\tsed -e "s@^${casefile}@@" -i "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" 2> /dev/null || true\n'
         '\t\t\t\tsed -e \'/^$/d\' -i "${NHOPKG_TMPDIR}/.${PKG_DISPLAY_NAME}-${pkgversion}-${pkgrevision}-installed.log" 2> /dev/null || true'),
    ],
    # Signing mutants, used by check-repo-signing.sh. The first one lives in
    # libnhopkg_crypto, the other two in nhopkg-repos.
    #
    # Without --batch/--yes a gpg that finds an existing .asc asks on the
    # terminal. Its question goes to stderr, which used to be redirected to
    # /dev/null, so the run just sat there.
    "pre-sign-interactive": [
        ('\tcrypto_sign_key_usable "${key}" || return 1\n'
         '\n'
         '\tcrypto_gpg_sign_opts\n'
         '\tlocal _csf_err\n'
         '\t_csf_err=$(gpg "${CRYPTO_GPG_SIGN_OPTS[@]}" --default-key "${key}" \\\n'
         '\t\t--detach-sign --armor --output "${output}" "${file}" 2>&1 >/dev/null)\n'
         '\tif [[ $? -eq 0 && -s "${output}" ]]; then\n'
         '\t\treturn 0\n'
         '\tfi\n'
         '\t# Never leave a stale .asc behind: it would verify against the old data.\n'
         '\trm -f "${output}"\n'
         "\t[[ -n \"${_csf_err}\" ]] && echog \" *** GPG signing failed for $(basename \"${file}\"): ${_csf_err%%$'\\n'*}\" >&2\n"
         '\treturn 1\n',
         '\tgpg --default-key "${key}" --detach-sign --armor \\\n'
         '\t\t--output "${output}" "${file}" 2>/dev/null || return 1\n'
         '\treturn 0\n'),
    ],
    # The old detection loop looked in the extraction directory, which only
    # ever held data.tar.zst, so an already signed .nho was signed again.
    "pre-sign-resign": [
        ('\t\t\thas_sig=0\n'
         '\t\t\twhile IFS= read -r _nh_sig_entry; do\n'
         '\t\t\t\tcase "${_nh_sig_entry}" in\n'
         '\t\t\t\t\tsignature*.gpg) has_sig=1; break ;;\n'
         '\t\t\t\tesac\n'
         '\t\t\tdone < <(tar tf "$pkgpath" 2>/dev/null)\n'
         '\n'
         '\t\t\tif [[ ${has_sig} -eq 1 ]]; then\n',
         '\t\t\thas_sig=0\n'
         '\t\t\tif [[ ${has_sig} -eq 1 ]]; then\n'),
    ],
    # A failed signature used to be indistinguishable from a successful one:
    # "Signed." was printed, no warning, no count.
    "pre-sign-silent": [
        ('\t\t\t\tif crypto_sign_package_ext "$pkg_tmp/data.tar.zst" "$pkg_tmp" "${SIGN_KEY}" &&\n'
         '\t\t\t\t\t[[ -s "$pkg_tmp/signature.gpg" ]] &&\n'
         '\t\t\t\t\t_nh_repack_signed "$pkgpath" "$pkg_tmp"; then\n'
         '\t\t\t\t\techog "   - Signed."\n'
         '\t\t\t\telse\n'
         '\t\t\t\t\techog " *** WARNING: unable to sign ${meta_name}; publishing without signature." >&2\n'
         '\t\t\t\t\t_nh_unsigned=$((_nh_unsigned + 1))\n'
         '\t\t\t\tfi\n',
         '\t\t\t\tif crypto_sign_package_ext "$pkg_tmp/data.tar.zst" "$pkg_tmp" "${SIGN_KEY}" || true; then\n'
         '\t\t\t\t\techog "   - Signed."\n'
         '\t\t\t\tfi\n'),
    ],
    # bin_install_setting_up() in src/nhopkg.in used to pick the hook with
    # "declare -f npostinstall_${part}" against the shell's global function
    # namespace. get_nhoid_data() sources every nhoid into that namespace, so
    # (1) a split with no npostinstall_<part>() never ran the generic
    # npostinstall() fallback that build_nhoid_to_bin() puts in the .nho, and
    # (2) a recipe or dependency loaded earlier in the same run could leave a
    # npostinstall_<part>() behind that the current split then executed.
    "pre-split-postinstall-declare-f": [
        ('\t# MODO NORMAL → ejecutar como siempre\n'
         '\t# -------------------------------------------------\n',
         '\t# MODO NORMAL → ejecutar como siempre\n'
         '\t# -------------------------------------------------\n'
         '\tif declare -f npostinstall${part:+_}${part} >/dev/null 2>&1; then\n'
         '\t\tnpostinstall${part:+_}${part}\n'
         '\telse\n'
         '\t\tnoemptyfuncs\n'
         '\tfi\n'
         '\treturn 0\n'),
    ],
}

for marker in MUTANTS.get(mutant, []):
    old, new = marker
    if old not in s:
        sys.exit("the marker for the '%s' mutant is no longer in %s:\n"
                 "  %r\n"
                 "Update tests/lib.sh, or the test below is not testing what it claims." % (mutant, path, old))
    s = s.replace(old, new)

io.open(path, "w", encoding="utf-8").write(s)
PY
	[[ $? -eq 0 ]] || die "could not apply the '${mutant}' mutant (see above)"
	note "applied the '${mutant}' mutant: this run reproduces a fixed defect on purpose"
}

# setup_tool [mutant]
# Only the tools are rebuilt here. The packages and the repositories a test
# has already produced stay put, so a later section can inspect what an
# earlier one left behind. Use clean_workspace for a blank slate.
setup_tool() {
	local mutant="${1:-clean}"
	rm -rf "${TOOLDIR}"
	mkdir -p "${TOOLDIR}" "${REPOS}" "${LOGS}"
	write_crypto_stub
	neuter_root_check
	case "${mutant}" in
		clean) : ;;
		*) apply_mutant "${mutant}" ;;
	esac
	# Point the tools at the build instead of at an installed copy. The
	# libraries are loaded from these, not from $prefix.
	export NHOPKG_CONF=/etc/nhopkg/nhopkg.conf
	export NHOPKG_LIB="${BUILDDIR}/src/libnhopkg"
	export NHOPKG_NHOID_LIB="${BUILDDIR}/src/libnhoid"
	export NHOPKG_TOOLCHAIN_LIB="${BUILDDIR}/src/libnhopkg_toolchain"
	export NHOPKG_CRYPTO_LIB="${TOOLDIR}/crypto_stub"
	export NHOPKG_SOURCES_LIB="${BUILDDIR}/src/libnhopkg_sources"
}

# setup_signing_crypto [mutant]
# Use the generated crypto library instead of the no-op stub, so signing tests
# exercise the real code. A mutant is applied to a copy under TOOLDIR, never to
# the source or to the generated library.
setup_signing_crypto() {
	local mutant="${1:-clean}"
	local src="${BUILDDIR}/src/libnhopkg_crypto"
	local dst="${TOOLDIR}/crypto_signing"
	[[ -f "${src}" ]] || die "not found: ${src}"
	cp "${src}" "${dst}" || die "could not copy ${src} to ${dst}"
	[[ "${mutant}" == "clean" ]] || apply_mutant_to "${dst}" "${mutant}"
	export NHOPKG_CRYPTO_LIB="${dst}"
}

clean_workspace() { rm -rf "${WORK}"; mkdir -p "${WORK}"; }

# add-to-repo refuses to create the repository directory, so a test that wants
# one creates it and then says what goes in it.
repos_add() { # repos_add <repo-dir> <package>...
	local repo="$1"; shift
	mkdir -p "${repo}"
	( cd "${PKGDIR}" && "${TOOLDIR}/nhopkg-repos" -o "${repo}" -A "$@" )
}

# ---------------------------------------------------------------------------
# Reading a repository
# ---------------------------------------------------------------------------

# Canonical identity of a .nho, from its own nhoid. Never parsed from the
# file name: names and versions contain dashes, and the file name carries the
# repository version rather than the release.
nho_id() {
	tar xfO "$1" nhoid 2>/dev/null | awk -F'\t' \
		'/^# Name:/{n=$2} /^# Version:/{v=$2} /^# Release:/{r=$2} END{print n"-"v"-"r}'
}

# Every id in a repository directory, as read from the packages on disk.
ids_on_disk() {
	local f out=""
	for f in "$1"/*.nho; do
		[[ -f "${f}" ]] || continue
		out="${out} $(nho_id "${f}")"
	done
	printf '%s\n' ${out}
}

# Regular entries of an index, aliases excluded. Plain "tar tf" does not say
# which entries are symlinks, so the long listing is used and the mode decides.
index_entries() {
	zstd -dc "$1" 2>/dev/null | tar tvf - 2>/dev/null |
		awk '$1 !~ /^l/ { n=$NF; sub(/^\.\//, "", n); print n }' |
		grep -v '^$' | sort -u
}

# Every entry of an index, aliases included. For a symlink the last field of
# the long listing is the target, not the name, so the " -> target" tail has to
# come off before reading it.
index_all_entries() {
	zstd -dc "$1" 2>/dev/null | tar tvf - 2>/dev/null |
		sed -e 's/ -> .*$//' |
		awk '{ n=$NF; sub(/^\.\//, "", n); print n }' |
		grep -v '^$' | sort -u
}

packages_index() { index_entries "$1/core.packages.tar.zst"; }
files_index()    { index_entries "$1/core.files.tar.zst"; }

# ---------------------------------------------------------------------------
# Assertions
# ---------------------------------------------------------------------------

T_PASS=0
T_FAIL=0

ok()  { T_PASS=$((T_PASS + 1)); printf '  ok    %s\n' "$*"; }
bad() { T_FAIL=$((T_FAIL + 1)); printf '  FAIL  %s\n' "$*"; }

assert_eq() { # <expected> <got> <label>
	[[ "$1" == "$2" ]] && ok "$3" || bad "$3 (expected '$1', got '$2')"
}

assert_status() { # <expected> <got> <label>
	assert_eq "$1" "$2" "$3"
}

assert_contains() { # <haystack> <needle> <label>
	grep -qF -- "$2" <<<"$1" && ok "$3" || bad "$3 (not found: '$2')"
}

assert_missing() { # <haystack> <needle> <label>
	grep -qF -- "$2" <<<"$1" && bad "$3 (unexpectedly present: '$2')" || ok "$3"
}

assert_in_list() { # <list> <item> <label>
	grep -qxF -- "$2" <<<"$1" && ok "$3" || bad "$3 ('$2' not in the list)"
}

assert_not_in_list() { # <list> <item> <label>
	grep -qxF -- "$2" <<<"$1" && bad "$3 ('$2' is in the list)" || ok "$3"
}

assert_file()    { [[ -f "$1" ]] && ok "$2" || bad "$2 (missing file: $1)"; }
assert_no_file() { [[ -e "$1" ]] && bad "$2 (still there: $1)" || ok "$2"; }

# Print the counts to stderr and return the number of failures, so a test can
# end with "exit $(t_summary)" without the report ending up in the exit status.
t_summary() {
	printf '\n  %d passed, %d failed\n' "${T_PASS}" "${T_FAIL}" >&2
	printf '%d' "${T_FAIL}"
}
