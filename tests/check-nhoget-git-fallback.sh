#!/bin/bash
# nhoget Git fallback: GIT_TARBALL=yes|auto|no and the archive URL mapping.
#
# git is not always there (minimal live systems) and it is not always healthy
# (a server that stops responding, a broken remote). nhoget now maps the
# supported forges to their source archive and can use it instead of git:
#
#   GIT_TARBALL=yes  -> archive only, git is never run
#   GIT_TARBALL=auto -> git first, archive when git is missing/fails/times out
#   GIT_TARBALL=no   -> git only, a failure stays a failure
#
# Everything here runs against the real generated libnhopkg_download, with git
# and the network stubbed out where a run would otherwise need them.

set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

clean_workspace
ensure_build

LIB="${BUILDDIR}/src/libnhopkg_download"
[[ -f "${LIB}" ]] || die "not found: ${LIB} (run meson setup first)"

# The download library is self-contained, so sourcing it defines the real
# functions without pulling in the rest of the tools.
# shellcheck disable=SC1090
. "${LIB}"

FS="${WORK}/git-fallback"
EMPTY_BIN="${FS}/empty-bin"
FAKE_BIN="${FS}/fake-bin"
mkdir -p "${FS}" "${EMPTY_BIN}" "${FAKE_BIN}"

# ---------------------------------------------------------------------------
# 1. The forge -> archive mapping
# ---------------------------------------------------------------------------

url="$(nhoget_git_to_tarball_url 'https://github.com/user/repo.git' 'main')" 2>/dev/null
assert_eq "https://github.com/user/repo/archive/main.tar.gz" "${url}" \
	"GitHub maps to a branch/tag archive"

url="$(nhoget_git_to_tarball_url 'https://github.com/user/repo')" 2>/dev/null
assert_eq "https://github.com/user/repo/archive/HEAD.tar.gz" "${url}" \
	"an empty ref asks for HEAD (the default branch)"

url="$(nhoget_git_to_tarball_url 'git+https://github.com/user/repo.git' 'dev')" 2>/dev/null
assert_eq "https://github.com/user/repo/archive/dev.tar.gz" "${url}" \
	"the git+ prefix and the .git suffix are both tolerated"

url="$(nhoget_git_to_tarball_url 'https://gitlab.com/neonatox-sources/project.git' 'main')" 2>/dev/null
assert_eq "https://gitlab.com/neonatox-sources/project/-/archive/main/project-main.tar.gz" "${url}" \
	"GitLab maps to /-/archive/<ref>/<repo>-<ref>.tar.gz"

url="$(nhoget_git_to_tarball_url 'https://codeberg.org/user/repo.git' 'v1.0')" 2>/dev/null
assert_eq "https://codeberg.org/user/repo/archive/v1.0.tar.gz" "${url}" \
	"Codeberg maps to archive/<ref>.tar.gz"

status=0
url="$(nhoget_git_to_tarball_url 'https://example.com/user/repo.git' 'main' 2>/dev/null)" || status=$?
assert_status 1 "${status}" "an unsupported forge is refused"
assert_eq "" "${url}" "and no URL is printed for it"

status=0
nhoget_git_to_tarball_url 'git@github.com:user/repo.git' 'main' >/dev/null 2>&1 || status=$?
assert_status 1 "${status}" "the SSH form has no archive mapping"

# ---------------------------------------------------------------------------
# 2. GIT_TARBALL=yes never runs git
# ---------------------------------------------------------------------------

printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 0\n' \
	"${FS}/git-yes.log" > "${FAKE_BIN}/git"
chmod 0755 "${FAKE_BIN}/git"

(
	PATH="${FAKE_BIN}:${PATH}"
	GIT_TARBALL=yes
	nhoget_vcs_git_tarball() { : > "${FS}/yes-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/yes-dest" ''
) >/dev/null 2>&1
assert_file "${FS}/yes-called" "GIT_TARBALL=yes takes the archive path"
assert_no_file "${FS}/git-yes.log" "and never calls git"

# ---------------------------------------------------------------------------
# 3. GIT_TARBALL=auto falls back when git is not installed
# ---------------------------------------------------------------------------

(
	PATH="${EMPTY_BIN}"
	GIT_TARBALL=auto
	nhoget_vcs_git_tarball() { : > "${FS}/missing-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/missing-dest" ''
) >/dev/null 2>&1
assert_file "${FS}/missing-called" "auto falls back when git is not installed"

# The default is auto, so an unset GIT_TARBALL behaves the same way.
(
	PATH="${EMPTY_BIN}"
	unset GIT_TARBALL
	nhoget_vcs_git_tarball() { : > "${FS}/default-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/default-dest" ''
) >/dev/null 2>&1
assert_file "${FS}/default-called" "GIT_TARBALL is auto by default"

# ---------------------------------------------------------------------------
# 4. GIT_TARBALL=no keeps a missing git as a failure
# ---------------------------------------------------------------------------

status=0
(
	PATH="${EMPTY_BIN}"
	GIT_TARBALL=no
	nhoget_msg() { printf '%s\n' "$*" >> "${FS}/spoken-no"; }
	nhoget_vcs_git_tarball() { : > "${FS}/no-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/no-dest" ''
) || status=$?
assert_status 1 "${status}" "GIT_TARBALL=no refuses the missing-git fallback"
assert_no_file "${FS}/no-called" "and does not fetch an archive"
assert_contains "$(cat "${FS}/spoken-no" 2>/dev/null)" "git is not installed" \
	"and says why it failed"

# ---------------------------------------------------------------------------
# 5. Retry exhaustion: auto falls back, no does not
# ---------------------------------------------------------------------------

# A git that always fails, and logs how many times it was asked to clone.
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 1\n' \
	"${FS}/git-fail.log" > "${FAKE_BIN}/git"
chmod 0755 "${FAKE_BIN}/git"

status=0
(
	PATH="${FAKE_BIN}:${PATH}"
	GIT_TARBALL=auto
	NHOGET_GIT_RETRIES=2
	NHOGET_GIT_TIMEOUT=0
	nhoget_vcs_git_tarball() { : > "${FS}/retry-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/retry-dest" ''
) >/dev/null 2>&1 || status=$?
assert_status 0 "${status}" "auto falls back after the retries are exhausted"
assert_eq "2" "$(grep -c '^clone ' "${FS}/git-fail.log" 2>/dev/null || echo 0)" \
	"git is attempted NHOGET_GIT_RETRIES times"
assert_file "${FS}/retry-called" "and the archive fallback runs"

printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 1\n' \
	"${FS}/git-fail-no.log" > "${FAKE_BIN}/git"
chmod 0755 "${FAKE_BIN}/git"

status=0
(
	PATH="${FAKE_BIN}:${PATH}"
	GIT_TARBALL=no
	NHOGET_GIT_RETRIES=1
	NHOGET_GIT_TIMEOUT=0
	nhoget_msg() { printf '%s\n' "$*" >> "${FS}/spoken-fail"; }
	nhoget_vcs_git_tarball() { : > "${FS}/fail-called"; return 0; }
	nhoget_vcs_git 'https://github.com/user/repo.git' "${FS}/fail-dest" ''
) || status=$?
assert_status 1 "${status}" "GIT_TARBALL=no keeps the clone failure"
assert_no_file "${FS}/fail-called" "and does not fetch an archive"

# ---------------------------------------------------------------------------
# 6. The archive really lands, with the fake .git
# ---------------------------------------------------------------------------

mkdir -p "${FS}/archive/repo-main"
printf 'payload\n' > "${FS}/archive/repo-main/payload.txt"
tar czf "${FS}/archive.tar.gz" -C "${FS}/archive" repo-main

DEST="${FS}/extracted"
(
	mkdir -p "${FS}/tmp"
	TMPDIR="${FS}/tmp"
	# nhoget_url would reach the network; hand it the local archive instead.
	nhoget_url() { cp "${FS}/archive.tar.gz" "$2"; }
	nhoget_vcs_git_tarball 'https://github.com/user/repo.git' "${DEST}" ''
) >/dev/null 2>&1
assert_file "${DEST}/payload.txt" "the archive is unpacked into the destination"
assert_file "${DEST}/.git/config" "a fake .git is written for compatibility"
assert_contains "$(cat "${DEST}/.git/HEAD" 2>/dev/null)" "refs/heads/master" \
	"and its HEAD points at a branch"

exit "$(t_summary)"
