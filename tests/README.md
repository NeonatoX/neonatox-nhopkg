# Test suite

Tests for nhopkg, run against the **real generated tools** from the build
directory. There is no mock of the code under test: `tests/lib.sh` copies
`builddir/src/nhopkg-repos` and only replaces the root check. GPG is stubbed
by default; `check-repo-signing.sh` is the exception: it loads the real
generated crypto library and stands in for `gpg` itself, so the signing code
is exercised and its arguments can be inspected.

```sh
tests/run-all.sh                        # everything
tests/run-all.sh check-add-to-repo.sh   # one file
meson compile -C builddir check         # the same, through meson
```

Everything lands in `builddir/tests-tmp/` (override with `NHOPKG_TEST_TMPDIR`),
which is inside the ignored build directory, so the source tree stays clean.
Logs of the tool's own output are written to `builddir/tests-tmp/logs/`.

## Files

| File | What it does |
|---|---|
| `lib.sh` | Shared harness. Not a test. Build freshness, the tool under test, the crypto stub, reading a repository, assertions. |
| `make-packages.sh` | Generates the `.nho` packages. Run on its own to look at them. |
| `check-add-to-repo.sh` | Validation, rejection, and index consistency. |
| `check-repo-signing.sh` | `-A` publishes real signatures: packages and metadata, updates, missing key, and no interactive `gpg`. |
| `check-source-index.sh` | Source index: golden `nhoid` fixtures, offline generator and live GitLab collector against a REST stub (Etapas 0-2). |
| `check-source-index-sync.sh` | `nhopkg -U` synchronising the optional source index from a local HTTP server (Etapa 3). |
| `check-source-index-client.sh` | `nhopkg-src` querying the local index and `--get-source --from-index` (Etapa 4). |
| `check-source-index-build.sh` | Indexed recipes in `nhopkg -C` and the opt-in build-dep fallback (Etapa 5). |
| `check-retired-metadata.sh` | Retiring a version must not leave its entry behind. |
| `check-package-compress.sh` | The client's packaging step: the installed file list has to reach `data.tar.zst` whole, and a split must search it once. |
| `check-build-capture.sh` | What a recipe installs has to reach the package: the marker, the `find` predicate, the filters that drop build-tree paths, and a whole `.nho` for the base package and for a split. |
| `check-splits-scale.sh` | Split packages: a hook body has to survive, and a per-part field has to be found literally. |
| `check-split-git-clone.sh` | Split packages from a git source: N parts must clone once, not N times. |
| `check-nhoget-git-fallback.sh` | `nhoget` Git source fallback: forge archive mapping and `GIT_TARBALL=yes|auto|no`. |
| `check-split-source-reuse.sh` | Split packages from a tarball: N parts must not decompress it once each. |
| `check-split-installed-check.sh` | A split built again must be checked for an installed copy before compiling/installing it. |
| `check-installed-size.sh` | `Installed-Size` must count each installed path once, however often the list names it. |
| `check-packaging-no-host-writes.sh` | `--packaging` must not touch the live system: the installed package, the dependencies, the caches and the locate database. |
| `check-self-provide.sh` | A runtime `Dep(post)` on a split built in the same run must resolve without aborting the build. |
| `check-lock-in-chroot.sh` | `check_if_running()` must create the lock directory when `/var/lock` is a dangling symlink. |
| `check-backup-config.sh` | `# Backup:` config-file preservation: a single listed path survives the backup/restore cycle; the documented multi-path and glob forms are asserted (currently exposes the reported bug). |
| `run-all.sh` | Runs every `check-*.sh` and summarises. |

Naming matters: the files are `check-*.sh`, not `test-*.sh`, because
`.gitignore` has a `test-*` rule that would swallow them.

## What `check-source-index.sh` covers

Etapas 0-2 of the source-index proposal. No client code is involved: this checks
the contract inputs and the server-side generator only. The live collector runs
against `fixtures/source-index/gitlab-stub.py`, a local REST stub, so no network
access or GitLab credentials are needed.

- **The fixtures are real.** The two `kinfocenter` `nhoid` files were fetched from
  the GitLab API (`main` and `musl`), are byte-identical to what is published, and
  pass the real `nhopkg-src --validate`. A deliberately broken one is rejected.
- **The published index is byte-exact.** The tar holds one `rama/proyecto` and one
  `rama/proyecto.sourceinfo` per valid entry; the `nhoid` inside compares equal to
  the fixture with `cmp`.
- **The sidecar carries provenance.** Commit, URL, canonical ref, extra-files
  marker, indexed epoch and the SHA256 of the cached `nhoid` are all asserted.
- **Invalid entries are excluded, not published.** They are named in `report.txt`
  with their rejection reason, so a bad recipe cannot silently become an installable
  entry.
- **No `.srcnho` yet.** At this stage the sidecar's `Source-Artifact` is empty and
  the output tree contains no artefact. Signatures are optional and exercised with
  a stand-in `gpg`.
- **The live collector walks GitLab.** Pagination, `--limit`, branch filtering,
  tree-based `Source-Extra-Files`, a 404 tree, the derived clone URL and the
  commit-keyed cache are checked through the stub's request log; a second run
  reports `reused=4` and makes no raw `nhoid` download.
- **Rate limits do not break a run.** The stub injects one HTTP 429 with a short
  `Retry-After`; the retry is logged and `--rate` throttling is measured.
- **Invalid live recipes behave like invalid fixtures.** They are excluded,
  named in `report.txt`, and do not stop the valid entries from publishing.

`--from-index` and the `nhopkg -C` cache are covered by their own stages, not
here (Etapas 4 and 5 respectively).

## What `check-source-index-sync.sh` covers

Etapa 3: the real generated `nhopkg -U` against a local HTTP server serving a
binary repository and an index produced by the real generator. Root is stubbed
through a copy of `libnhopkg`; the download, crypto and source-index libraries
are the generated ones. `fixtures/source-index/repo-server.py` logs every
request so the test can tell what was actually downloaded.

- **Without `NHOPKG_SOURCES_REPO` nothing changes.** `-U` syncs the binary
  repository, never asks for the source index and creates no `sources/` tree.
- **With the variable set, the index is installed.** `lastsync`,
  `core.sources.tar.zst` and `content.source.db.zst` are downloaded, verified
  when configured, and expanded to `sources/<ref>/packages/`; the published
  `nhoid` files compare byte-for-byte with the fixtures.
- **An unchanged index is skipped.** The second run reports "already up to
  date" and does not download the tarball again.
- **Signatures matter only to the source index.** A good `.asc` is accepted; a
  bad one with `NHOPKG_REQUIRE_SIGNED_METADATA=yes` prevents the index from
  being installed while the binary update still succeeds.

## What `check-source-index-client.sh` covers

Etapa 4: the real generated `nhopkg-src` reading an index produced by the real
generator and installed under a simulated `NHOPKG_LOCALSTATEDIR`. Clones go
through a logging `nhoget_vcs` stub, so the test can tell when the network path
would have been used.

- **Clone ref and index ref are separate.** `nhopkg_map_git_ref()` still maps an
  empty branch and `glibc` to `main` for whole-index queries, but
  `nhopkg_git_clone_ref()` leaves an empty branch empty so Git picks the
  repository's own default (`main` or `master`). Both clone sites use it.
- **Project lookup can find non-main refs.** `source_index_find_project_ref()`
  prefers `main`, then `master`, then the first other non-`musl` ref; `musl` is
  chosen only when explicitly requested. The sidecar's `Source-Ref` is what
  gets reported and cloned when extras are needed.
- **Queries are offline.** `--list-sources` and `--search-sources` find recipes
  by name, group, description and dependency; `--show-source` prints the sidecar
  and the cached recipe. None of them calls git.
- **Cached recipes are verified.** `--show-source` and `--get-source` refuse a
  `nhoid` whose SHA256 no longer matches the sidecar.
- **`--from-index` means "metadata from the index", not necessarily offline.**
  A recipe with `Source-Extra-Files: none` is deployed with zero git calls; one
  with extras clones with the resolved ref and then uses the indexed `nhoid`,
  never the repository's copy. It stays available even with
  `NHOPKG_USE_SOURCE_INDEX=no`, which only gates implicit `-C` reuse.
- **Ref resolution is explicit.** An explicit `--ref` wins over the configured
  branch; the branch comes from `NHOPKG_GIT_BRANCH` when no `--ref` is given.

## What `check-source-index-build.sh` covers

Etapa 5: both super-build clone sites now call `source_index_get_sources()`.
The real generated library runs against an index produced by the real
generator; a logging `nhoget_vcs` stub is the only stand-in for git, so clone
counts and refs are direct observations rather than source-text assertions.

- **Index reuse is opt-in.** The generated config defaults to
  `NHOPKG_USE_SOURCE_INDEX=no`; with `no`, a valid cached recipe is ignored and
  the repository is cloned, so the build follows HEAD. Setting it to `yes`
  restores the cached path below.
- **No extras means no clone.** With index reuse enabled, a verified entry is
  copied byte for byte into the destination; `glibc` and an empty branch both
  find the `main` index when that is the only ref holding the recipe.
- **Extras mean one clone.** The clone uses the sidecar's ref (`master`
  included), and the indexed `nhoid` replaces the one from HEAD so the
  published recipe wins.
- **A `master`-only recipe is found with no branch set.** Its sidecar is used
  instead of guessing `main`, and no clone is needed.
- **A `master`+`musl` recipe picks `master` when no branch is set.** The `musl`
  variant is selected only with an explicit ref.
- **A missing or corrupt entry is not cached.** Without an entry, or when the
  SHA256 no longer matches, the old clone path runs (one clone); an explicit
  `musl` branch clones `musl`, while an empty branch leaves the ref to Git.
- **The fallback is doubly opt-in.** It needs both
  `NHOPKG_USE_SOURCE_INDEX=yes` and `NHOPKG_AUTO_SOURCE_FALLBACK=yes`. Either
  variable at `no` leaves the tried set empty and starts no child. With both
  `yes`, an indexed `BuildDep` is announced and chained through
  `nhopkg -C <dep>`; version constraints are stripped to the package name, and
  `--packaging` is forwarded when the parent is packaging.
- **Chains terminate.** `SOURCE_FALLBACK_TRIED` cuts A→B→A, and
  `SOURCE_FALLBACK_DEPTH` (default cap 5) stops a long chain. A dependency with
  no index entry and a failed child are both reported as failures.
- **The resolution hook is narrow.** `dep_resolve_from_nhoid()` retries once
  only after a successful fallback; with the default or a refused fallback it
  keeps the original abort, it never applies to runtime dependencies, and
  optional build deps keep their soft-failure behaviour.

## What `check-add-to-repo.sh` covers

- **A valid batch lands.** Five packages are added in one call and every id on
  disk is in `core.packages`. Includes a metapackage, which has no
  `data.tar.zst` and therefore no file list by design, and a package whose file
  name contains a space.
- **A name that is a prefix of another does not eat it.** `alpha-devel` is
  published first and `alpha` second, because the old purge used a `name-*`
  glob and unindexed `alpha-devel` for good as soon as `alpha` was added.
- **Hostile packages are rejected with a reason.** Six of them, each breaking a
  different rule: a corrupt archive, a glob in the name, a slash, a traversal,
  an empty version, a shell metacharacter in the version. The batch keeps
  going, the valid package in it still goes in, and the exit status is 1.
- **A corrupt `.nho` in the repository is reported, not indexed.** An empty
  `.nho` makes the `awk` that reads its `nhoid` print `--`. That used to pass
  the guard and become a `grep -qxF -- <file>` with no pattern, which then
  waited for input on stdin. The run now names the package as having an
  unreadable `nhoid` and fails the integrity check; the test uses `timeout` so
  a regression fails instead of hanging the suite.
- **The audit catches what it was written for.** See "mutants" below.

## What `check-repo-signing.sh` covers

`nhopkg-repos -A` with signing enabled. The tool and `libnhopkg_crypto` are the
real generated ones; a logging `gpg` stand-in writes signatures carrying the
SHA256 of the signed data, so the test can verify them with the real
`crypto_verify_file()` without needing a secret key. Every run has `stdin` from
`/dev/null` under `timeout`, so a hidden prompt fails the test instead of
hanging it.

- **A first batch is really signed.** Each `.nho` carries `signature.gpg`
  matching its `data.tar.zst` (including the file name with a space), and all
  four metadata files have a matching `.asc`. The crypto library verifies both
  kinds of signature. This also pins the repack: writing to a relative
  `$pkgpath` after `cd` into a temp dir left the original, unsigned `.nho`
  published, and extracting only `data.tar.zst` dropped `nhoid` from it.
- **Published packages are 0644.** `mktemp` creates the repack file as 0600
  and both `mv` and `cp` keep that mode, so signing published a `.nho` only
  the packager could read. Both the repack and the copy into the repository
  now normalise it to 0644.
- **GPG is non-interactive.** Every call has `--batch --yes --no-tty`, the
  configured passphrase file is passed with `--pinentry-mode loopback`, and the
  fake records any "Overwrite?" question in a separate log (the defective code
  hid it by redirecting stderr to `/dev/null`). No prompt is ever recorded on a
  working run, including an update that regenerates existing `.asc` files.
- **An existing signature is respected.** A package that already carries
  `signature.gpg` is reported as "Already signed." and is not signed again;
  only the new package and the four metadata files are signed.
- **A missing key publishes without a signature.** The warning names the
  package, the summary counts it, no signing is attempted at all, the metadata
  signatures of the previous run are removed instead of being left stale, and
  the exit status stays 0. That is the chosen policy: warn and publish, never
  block on a pinentry and never claim a signature that was not made.
- **The defects are written down as tests.** Four mutants restore the
  interactive `gpg` call, the old "is it signed?" check over the extraction
  directory, the unconditional "Signed." message, and the missing chmod after
  the repack and the copy. Each is asserted to reproduce its damage.

## What `check-retired-metadata.sh` covers

Publishing `zeta 1.0-rc1` and then adding `zeta 1.0` retires the prerelease.

- **The metadata goes with the package.** The retired id leaves `core.packages`
  and `core.files`, and the name aliases are still published, pointing at the
  version that survived. Before this, the index advertised a version that could
  not be downloaded.
- **An entry with no archive behind it is reported, not failed.** The message
  names the exact id and says which index it is in, the summary counts them, and
  the exit status stays 0. Failing would break every repository already damaged,
  with no way out.
- **2a does not repair an already damaged repository.** Purging is coupled to
  retiring, and the retired `.nho` is long gone, so nothing triggers it. Stated
  as a test so it stays a known limitation rather than a surprise.

## What `check-package-compress.sh` covers

The last step of a build: the list of installed files becomes `data.tar.zst`.

`tar -C dir cp --files-from=list` is a trap. The `cp` is GNU tar's old-style
bundling of `-c` and `-p`, and it is only parsed when the first argument is not
an option. With `-C` in front, GNU tar and BusyBox tar both read the line as "no
operation letter", write nothing and exit non-zero. The error went to
`/dev/null` and the status a pipeline returns is `zstd`'s, not `tar`'s, so the
build carried on and published an archive that was valid and completely empty: a
package that installs and brings nothing.

- **Both branches of the step run whole.** `--packaging` (file list relative to
  DESTDIR, `tar -C`) and a live install (absolute paths, no `-C`). The archive
  holds both files, the mode survives, and the hardlink between them survives.
  This is checked with GNU tar and, when `builddir/.nhopkg-tools/busybox` is
  there, with the BusyBox applet as well.
- **The status is not lost again.** `tar`'s own exit status is read through
  `PIPESTATUS[0]`, and an empty `data.tar.zst` is refused: the mutants below
  show the guard aborting the build instead of shipping the empty archive.
- **The defect itself is written down as a test.** With both changes reverted,
  the step is asserted to exit 0 and leave a 0-byte payload. That is the bug,
  kept visible so it is not forgotten rather than so it is tolerated.
- **A split searches the files once.** `build_make_binary_package()` has always
  done the search itself. The split loops used to do it as well, right before
  calling it, and `installed.log` is opened with `>>`: every path went in twice,
  so each split shipped duplicate members in `data.tar.zst` and an
  `Installed-Size` summed over the doubled list. Both split loops are asserted
  to have no extra search, and the mutation is demonstrated by appending the
  same path twice and watching the archive grow a second member. This was not a
  `--packaging` defect: it hit every split, packaging or not, because the
  packaging guard plays no part in it.

The client needs root, so the tool is not run as a program. The step is
*extracted* from the generated `builddir/src/nhopkg` and run verbatim in a
sandbox, against the same file list the build writes. If the step in
`src/nhopkg.in` moves or is renamed, `compress_step()` stops finding it and the
test dies with a message instead of passing quietly.

## What `check-build-capture.sh` covers

The step before the packaging one: `build_package_install()` stamps a marker and
runs `ninstall()`, then `build_search_for_files()` asks `find` what is newer than
that marker. Both halves of that comparison have been wrong, and neither shows
up until the package is installed.

- **The marker is stamped once, before the install.** Stamping it again after
  `ninstall()` made it the newest file on disk, so `find` reported nothing: the
  package installed and brought nothing or, with an empty file list,
  `build_make_binary_package()` refused with "Nhopkg can't install any file from
  this package". It hit the base package and every split alike, because they go
  through the same function.
- **The comparison is `-cnewer`, not `-newer`.** A recipe that installs with
  `cp -p` (or `install -p`, `rsync -a`, `tar -x`) preserves the modification
  time, and `-newer` drops exactly those files. `-cnewer` reads the inode change
  time, which creating the file always moves forward, so it keeps them. The
  BusyBox branch reads `%Z` for the same reason.
- **A whole `.nho` comes out**, for the base package and for a `lib32` split,
  and each carries only its own files. This is the coverage that was missing: a
  `.nho` is built from a split without root.
- **A build tree under the find root is filtered, not clipped.** The search
  walks `FIND_DIRS`, and `NHOPKG_BUILDIR` (`/usr/src/nhopkg`) sits under `/usr`,
  so the build tree is captured too and dropped through `NOUPGRADE_FILES`.
  Dropping it with an unanchored `sed -e "s@^<path>@@"` clipped a captured path
  that is a prefix of another -- `libdemo.so.0` against `libdemo.so.0.15.0`,
  which every libtool tree holds -- into a relative fragment (`.0.15.0`). The
  fragment reached `tar`, which refused the whole archive. The test runs the
  search with the build tree under the root and the root in `NOUPGRADE_FILES`,
  and asserts a `.nho` with only the installed files and no clipped fragment in
  the capture log.
- **The defects are written down as tests.** The three mutants below put each
  change back and are asserted to reproduce the damage: no capture and no `.nho`
  in the first case, a silently dropped file in the second, and no `.nho` at all
  in the third.

The client needs root, so the three functions are *extracted* from the generated
`builddir/src/nhopkg` and run verbatim in a sandbox, the way
`check-package-compress.sh` does. What is not under test is stubbed: the
signature, the binary nhoid, the `chown` of the output, the build time, the
display name, and the three-second `sleep`. If a function moves, `fn_body()`
stops finding it and the test dies with a message instead of passing quietly.

## What `check-splits-scale.sh` covers

A split part is not an opaque token: it is part of a field name
(`# Group_dev:`), of a function name (`npostinstall_dev()`) and of a file name
(`foo-dev.conf`). Two places interpolated it straight into a pattern, and both
failed silently -- the package built, was signed, was published, and only
broke later.

- **A hook body survives its own name.** The hook was taken with
  `sed -n '/^npostinstall_dev() {/,/^}/p' | sed "s|_dev||g"`, the substitution
  being meant to rename the header. It is global and unanchored, so it rewrote
  the body too: a hook installing `foo_dev.conf` shipped a hook installing
  `foo.conf`. The body, the braces and the `$` in it are now checked to arrive
  untouched, and the base package still falls back to the generic hook.
- **A per-part field is found literally.** `grep "^# Group_${part}:"` took the
  part raw. `Group_foo.bar:` also matches `Group_fooXbar:`, the first match wins,
  and the split shipped with the wrong group. Both the literal lookup and the
  repeated/suffixed forms (`Dep_dev(post)` twice becoming two `Dep(post)`) are
  checked, with a decoy field in the fixture.
- **A split lands in `extra` unless it asks for another repository.** The
  fallback used to be a `|| echo` after a pipeline, which never fired: without
  `pipefail` a pipeline returns its last command's status and `sed` exits 0 even
  when `grep` matched nothing. A split with no `Repository_<part>:` was published
  with no `Repository` field at all. The test pins the difference between the
  harness, which runs with `pipefail`, and `src/nhopkg.in`, which does not.
- **A split takes its own license, or inherits the package's.** `License` is not
  optional, so this is the one field where having none of your own is not the same
  as having none. A `docs` split under `CC-BY-SA-4.0` is the case that motivates
  it.
- **Split names are validated.** A part with a `/`, a part not starting
  alphanumeric and a duplicated part are refused, and a part named like the
  package is reported as a collision. `docs`, `python3.12`, `foo+bar` and `a-b`
  are accepted, and `docs` gets its `Arch: any` notice instead of an error.
- **150 splits are not truncated.** A 150-part nhoid validates, and removing
  three `ninstall_<part>()` out of the 150 yields exactly three errors -- if the
  loop stopped early or walked off, the count would not be three.
- **The defects are written down as tests.** The mutants below put both
  interpolations back and are asserted to reproduce the damage.

The client needs root, so the hook block is *extracted* from the generated
`builddir/src/nhopkg` and run verbatim in a sandbox, the way
`check-package-compress.sh` does; the three `nhoid_*` helpers are extracted from
the generated `builddir/src/libnhopkg`. If any of them move, the test dies with a
message instead of passing quietly. The validation half runs `nhopkg-src
--validate` for real, against the generated tool.

## What `check-split-installed-check.sh` covers

A split package built again has to be checked for an installed copy before it is
compiled and installed, the same way the base package is. The check builds the
installed name as `<base>-<part>`, but the split loop runs
`check_package_conflicts()` first, and that reads the split nhoid through
`get_basic_data()`, which overwrites the global `$pkgname` with the split name.
The lookup then asked for `<base>-<part>-<part>`, found nothing and returned
without checking anything: no UPDATE/REINSTALL prompt, no config backup and no
removal of the old split, which was then installed over without being retired.

- **Both per-part blocks reload the source metadata** before the check, so the
  lookup name is `<base>-<part>` and the installed copy is found. The build and
  super-build loops are extracted and run separately.
- **The check really runs.** With an installed copy on disk, the run reaches
  `backup_config_files()`, `remove_package()` and `remove_package_config_files()`,
  which is what a skipped check would not do.
- **The split nhoid stays in place** while the check runs, because
  `backup_config_files()` reads its `Backup` field; only `$pkgname` is reloaded
  from `.nhoid`.
- **The defect is written down as a test.** The `pre-split-installed-name` mutant
  drops the reload and the same run asks for `<base>-<part>-<part>`, backs up
  nothing and removes nothing.

The client needs root, so the per-part block is *extracted* from the generated
tool and run verbatim in a sandbox. `get_basic_data()`,
`get_package_display_name()`, `check_if_installed_package()` and
`dep_check_conflicts()` are the real ones; everything else writes to a canary.
If any of them move, the test dies with a message instead of passing quietly.

## What `check-split-git-clone.sh` covers

- **The clone outlives the per-part cleanup.** The split loop keeps its clone
  outside `${NHOPKG_TMPDIR}`, which `cleanup_tmp_dir()` wipes at the top of
  every part. This is asserted on the generated client, because the failure is
  that the destination *looks* fine and the cache branch is simply never
  reached.
- **The loop does not delete the clone it just made**, and copies the nhoid out
  instead of moving it. Both used to be harmless because the clone was thrown
  away afterwards; once it is reused, a tracked file taken out of it has to
  leave a clone the next part can still read.
- **`nhoget_vcs_git()` really does reuse a destination that already holds a
  clone.** One local repository asked for three times into one destination: one
  `git clone`, two `Repository already exists. Updating...`. `git` is shimmed
  through `PATH` to count the clones, because that function prints "Cloning Git
  repository" on every call, reuse included, so its log line cannot tell the two
  apart. The repository is a local path, so the test needs no network.

- **The clone is cleaned with the build tree.** It has to survive
  `${NHOPKG_TMPDIR}` to be reused, so its lifetime is tied to the build tree's:
  `cleanup_build_dir()` collects both and asks once about both. Without that it
  would be a full clone of the upstream left on disk with nothing able to remove
  it. The test also checks that nothing is asked when there is nothing to remove,
  since that function runs once per part.

Reverting the clone fix makes four of its assertions fail, one per changed line.

This is a pure performance fix, so there is no mutant here and there is nothing
to compare byte for byte: the same `.nho` comes out either way, only the number
of clones differs. What is asserted is the invariant that makes the fix
possible -- a clone that survives to the next part.

## What `check-nhoget-git-fallback.sh` covers

git is not always installed on a minimal live system and it is not always
healthy. `nhoget` (and every caller of `nhoget_vcs git`, such as `nhopkg-src`)
now maps a supported forge to its source archive and can use it instead:

- **The mapping is the one `fake-git` used, with fixes.** GitHub, GitLab and
  Codeberg map to their archive URLs; an empty ref asks for `HEAD` (the
  repository's default branch) instead of guessing `master`, and GitHub accepts
  `archive/<ref>.tar.gz` for both branches and tags. The `git+` prefix and a
  trailing `.git` are tolerated, and an unsupported forge or the SSH form fails
  with the original error instead of a silent empty download.
- **`GIT_TARBALL=yes` never runs git.** The archive is fetched directly.
- **`GIT_TARBALL=auto` is the default.** With git missing it falls back; with
  git failing it retries `NHOGET_GIT_RETRIES` times (default `NHOGET_RETRIES`)
  and then falls back.
- **`GIT_TARBALL=no` keeps a failure a failure.** Missing or failing git is
  reported, and no archive is fetched.
- **The archive really lands.** It is unpacked with the same strip-components
  rule `fake-git` used, and a minimal `.git` is written so tools that probe for
  a repository keep working.

The URL mapping and the mode decisions need no network: the forge URLs are
checked directly, and the tarball is a local fixture served through a stubbed
`nhoget_url`. `nhoget_vcs_git_tarball()` and `nhoget_fetch_tarball()` are the
real ones.

## What `check-split-source-reuse.sh` covers

- **A tree with the source in it is kept.** `fetch_tarball_source()` returns
  without reaching `download_with_hash_check()`, which is asserted by making
  the download fail: a run that skips it succeeds, a run that attempts it does
  not. The URL is unresolvable, so the test needs no network.
- **An empty directory is not a tree.** `build_prepare()` creates the directory
  before it knows whether the unpack will succeed, so skipping on its presence
  would turn a failed download into a silent build against nothing. With no tree
  and with an empty one, the download is attempted and its failure is reported.
- **The VCS path is not caught by it.** `fetch_vcs_source()` runs `git clean
  -fd` on the tree when it updates, so a guard in front of it would change what
  each part gets. The test asserts the reuse check stays below the VCS dispatch.

Removing the guard fails two assertions; restoring it makes them pass again.

What this is not: it does not unpack once per build. `cleanup_build_dir()` runs
at the end of every part and deletes the tree under `-R`, so in recursive mode
the work is still repeated. The win is there only when the tree is kept between
parts.

## What `check-installed-size.sh` covers

- **A path listed more than once is counted once.** The per-part file list can
  name the same path several times, and the loop summing a `du` per line used to
  add it every time, so a split package declared about twice its real size. On
  linux-firmware that was 3248 KB declared against 1617 KB of files, 2.01x. The
  test covers the same path listed twice, five times, and a single large file
  listed four times, and pins the answer to the real on-disk total.
- **A listed path that no longer exists is skipped** without failing the block.
- **The log keeps its duplicates.** The block deduplicates the temporary copy it
  reads, on purpose: the packaging step reads the log and must keep seeing what
  it always saw. If that ever changes, the tar file list changes with it.
- **The dedup is in place, and not a pipe.** The loop assigns `PACKAGE_SIZE`, so
  piping the sorted output into it would run the loop in a subshell and the
  assignment would be lost, leaving `Installed-Size` at 0. The test fails if a
  pipe appears between the `sort` and the loop.

Removing the `sort -u` fails five assertions. `sort -u` with `-o FILE` works in
both GNU and BusyBox, and the codebase already uses it elsewhere.

## What `check-packaging-no-host-writes.sh` covers

`--packaging` promises a build that does not touch the live system, and it used
to mutate it in four places: it uninstalled the package that was already
installed, installed dependencies into `/`, refreshed the system caches and
rewrote the locate database. The build kept going in every case, so the only
warning was the damage itself.

- **The installed package is left alone.** The guard is inside
  `check_if_installed_package()`, so all four call sites get it. In packaging
  mode the run returns 0 with no prompt, no `backup_config_files` and no
  `remove_package`; outside packaging mode all three still happen.
- **Dependencies are never installed.** `dep_packaging_stop_if_missing()`
  names the missing required ones and exits 1 (the build's own `cleanup_tmp_dir`
  first), warns and carries on when only optional ones are missing, and says
  nothing when there is nothing to install. Both call sites, build and
  super-build, are extracted as a block and run three ways: packaging decides,
  packaging stops, live installs.
- **The locate database is left alone**, and `updatedb` still rewrites it
  outside packaging mode.
- **No cache of this system is touched.** All eight commands the shooter runs
  are shimmed through `PATH`, which is also what makes the control run safe to
  do on this machine: outside packaging mode the shims are what runs.
- **The defects are written down as tests.** The four mutants below put each
  guard back to the code it replaced, and each run reproduces the damage.

The build needs root, so nothing here runs as a program. Each function is
*extracted* from the generated tool and run verbatim in a sandbox, with
everything it calls stubbed to write into a canary file: a missing guard shows
up as a canary that is no longer empty. The dependency guard lives at its call
sites rather than inside a function, so the enclosing block is extracted whole.
If any of them move, `fn_body()` and `dep_block()` stop finding them and the
test dies with a message instead of passing quietly.

## What `check-self-provide.sh` covers

`nhopkg -b foo.srcnho` builds the base package first and resolves its
dependencies before that. When the base declares a runtime dependency on one of
its own splits (`# Splitpackage: lib` and `# Dep(post): foo-lib`), the split is
neither installed nor in a repo yet, so the resolver used to fail and the build
aborted with "dependency resolution failed for: foo-lib", even though the split
was about to be built later in the same run.

- **The self-provide hook resolves it.** A `required` or `optional` dep whose
  name is in `SELF_PROVIDED_NAMES` returns 0 with the cache tagged
  `self-split` and nothing queued for install. The version is compared against
  the source package's (`>=1.0` passes on 1.5, `>=99` does not and falls back to
  normal resolution).
- **Build dependencies are left alone.** A `BuildDep` is never self-provided:
  `nbuild()` needs the real files.
- **The behavior is bounded.** A different name, or no splits at all, changes
  nothing.
- **`dep_resolve_from_nhoid()` does not abort.** The whole path is exercised
  against a fixture nhoid, not just the helper.
- **The defect is written down as a test.** The `pre-self-provide` mutant takes
  the hook out and the same case fails to resolve, as it did before.

The resolver is plain library code, so this runs without root: the generated
`builddir/src/libnhopkg_udepsys` is sourced against an empty state directory,
one resolution per subshell. If the hook moves, the mutant marker in `lib.sh`
stops matching and the test dies with a message instead of passing quietly.

## What `check-lock-in-chroot.sh` covers

`NHOPKG_LOCKFILE` defaults to `/var/lock/nhopkg`, and `/var/lock` is usually a
symlink to `/run/lock`. On a booted system `/run` is a tmpfs mount, so the
directory exists or `mkdir -p` can create it. Inside a chroot `/run` is often
not mounted, the link dangles, and `mkdir -p` does not create the parents of a
symlink target: it fails with "No such file or directory" and nhopkg refuses to
start. `check_if_running()` now resolves the link and creates the real target.

- **A dangling absolute link is resolved and created.** The target points inside
  the sandbox, never at the host's `/run`, and the lock file is asserted to
  appear in it with the PID.
- **A relative link is resolved too** (`../run/lock`).
- **A link to an existing directory and a plain directory still work**, so the
  normal case is not broken by the fix.
- **A path that cannot be created still aborts**, with the reason reported: the
  fix must not turn a real error into a silent no-op.
- **The defect is written down as a test.** The `pre-dangling-lock` mutant puts
  the plain `mkdir -p` back and the dangling case aborts again, leaving no lock.

The client needs root, so `check_if_running()` is *extracted* from the generated
`builddir/src/nhopkg` and run verbatim in a sandbox, with `echog` stubbed. If the
function moves, `lock_fn()` stops finding it and the test dies with a message
instead of passing quietly. The sandboxed symlinks are absolute or relative
paths inside `builddir/tests-tmp/`, so the run never touches the host's `/run`.

## A pattern where a literal was meant

More than one defect here is the same shape, and it is worth naming: a variable
is pasted into a pattern that is then matched or substituted, when a literal or a
whole line was meant. The pattern is neither anchored nor escaped, so it matches
more than intended, and it does so silently -- the build carries on and the
damage only shows up later, somewhere else.

- The `name-*` purge unindexed `alpha-devel` as soon as `alpha` was added
  (`check-add-to-repo.sh`).
- `sed "s|_${part}||g"` rewrote the hook's body, not only its header
  (`check-splits-scale.sh`).
- `grep "^# Group_${part}:"` matched a decoy part that shares the text
  (`check-splits-scale.sh`).
- `sed -e "s@^<path>@@"` clipped a captured path that is a prefix of a longer
  one -- `libfoo.so.0` against `libfoo.so.0.15.0`, which a libtool build tree
  holds (`check-build-capture.sh`). The fragment (`.0.15.0`) then reached `tar`,
  which refused the whole package.

The fix is the same each time: do not let the variable be read as a pattern.
Match the literal with `grep -F`, match whole lines with `grep -xF -f`, put `--`
before an argument that may start with `-`, and keep an anchored, escaped pattern
only when a real pattern is what is wanted.

## Mutants

Some tests run the tool against a deliberately broken copy, to prove the test
would fail if the fix were reverted. The mutant is applied to the copy in
`builddir/tests-tmp/bin/`, never to the source.

| Mutant | Restores | Used by |
|---|---|---|
| `pre-fase1` | the `name-*` purge globs | `check-add-to-repo.sh` |
| `pre-grep-no-ddash` | the leading-dash guard and `--` before the grep pattern in the integrity audit | `check-add-to-repo.sh` |
| `pre-fase2a` | retiring a version without purging its index metadata | `check-retired-metadata.sh` |
| `pre-sign-interactive` | `gpg` without `--batch`/`--yes` in `crypto_sign_file()` | `check-repo-signing.sh` |
| `pre-sign-resign` | looking for a signature in the extraction directory instead of the `.nho` | `check-repo-signing.sh` |
| `pre-sign-silent` | claiming "Signed." without checking that a signature exists | `check-repo-signing.sh` |
| `pre-sign-mode-600` | the 0600 `mktemp`/`cp` mode surviving the repack and the copy | `check-repo-signing.sh` |
| `pre-explicit-tar-opts` | the old-style `cp` bundling after `-C` | `check-package-compress.sh` |
| `pre-compress-guard` | no `PIPESTATUS` check, no refusal of an empty archive | `check-package-compress.sh` |
| `pre-split-double-search` | the extra `build_search_for_files` in both split loops | `check-package-compress.sh` |
| `pre-preinstall-after-install` | the second `touch` of the marker, after the install | `check-build-capture.sh` |
| `pre-newer-not-cnewer` | `-cnewer` → `-newer` (and BusyBox `%Z` → `%Y`) | `check-build-capture.sh` |
| `pre-prefix-clip` | dropping NoUpgrade/vanished paths with an unanchored `sed` | `check-build-capture.sh` |
| `pre-split-hook-mangling` | the `s|_${part}||g` header rewrite in the split hooks | `check-splits-scale.sh` |
| `pre-split-field-regex` | the `grep "^# Group_${part}:"` per-part field lookup | `check-splits-scale.sh` |
| `pre-split-installed-name` | the source-metadata reload before the split's installed check | `check-split-installed-check.sh` |
| `pre-split-postinstall-declare-f` | `declare -f npostinstall_${part}` against the shell namespace instead of the nhoid | `check-splits-scale.sh` |
| `pre-packaging-keep-installed` | the packaging guard in `check_if_installed_package()` | `check-packaging-no-host-writes.sh` |
| `pre-packaging-install-deps` | the packaging guard at both dependency call sites | `check-packaging-no-host-writes.sh` |
| `pre-packaging-shooter` | the packaging guard in `shooter_updates()` | `check-packaging-no-host-writes.sh` |
| `pre-packaging-updatedb` | the packaging guard in `update_local_db()` | `check-packaging-no-host-writes.sh` |
| `pre-self-provide` | the self-provide hook in `_dep_resolve_single()` | `check-self-provide.sh` |
| `pre-dangling-lock` | the symlink resolution in `check_if_running()` | `check-lock-in-chroot.sh` |

`setup_tool <mutant>` in `lib.sh` applies a mutant to `nhopkg-repos`;
`apply_mutant_to <file> <mutant>` applies one to any other copy, which is what
the client's mutants and `setup_signing_crypto <mutant>` use. Their markers are
exact lines of the source, so
**reformatting those lines breaks the mutants**: the harness stops with a
message naming the marker instead of failing the test for an unrelated reason.
If that happens, update the marker in `lib.sh`.

The same applies to the two root checks that `lib.sh` neutralises.

## A trap worth knowing about

meson generates the scripts with `configure_file()`, which runs at **configure**
time. `ninja` alone does not pick up an edit to a `.in` file, so a test run
against a stale binary reports a working fix as a broken one. `ensure_build` in
`lib.sh` compares the timestamps of `src/*.in` against their output in
`builddir/src/` and reconfigures when they differ. Do not remove that check.

## What is not covered

- **The client.** Everything here drives `nhopkg-repos`. `nhopkg` itself
  (`nhopkg -S <pkg>`) needs real root, and that is the only reason it is not
  covered: the rest of the path is the same code under a different entry point.
  The layout is not a problem, by the way, and it is worth writing down so
  nobody wastes time on it: the publisher copies the `.nho` flat into
  `$REPO_ROOT/<repo>/` (`nhopkg-repos.in:701`) and the client builds exactly
  that remote filename from the `# OS:`/`# Arch:` fields in the index
  (`libnhopkg_udepsys.in:674`). The `repo/<repo>/packages/` directory the
  client uses holds the *unpacked* index, the plain nhoid files, not payloads.
- **Real GPG keys and pinentry.** `check-repo-signing.sh` exercises the real
  crypto code but stands in for `gpg`, so key generation, a real loopback
  passphrase and a real keyring are not covered. The same goes for the
  non-interactive guard in `crypto_generate_key()`: it is exercised as code,
  not with a broken or closed stdin.
- **`nhouser`, `nhopicker`** and the overlay tool: no tests yet. `nhoget` is
  covered only for the Git source fallback and its archive URL mapping
  (`check-nhoget-git-fallback.sh`); downloads, resume and the other backends
  have no dedicated test.
- **The client's build and install path**, beyond the packaging step of
  `check-package-compress.sh`, the capture of `check-build-capture.sh`, the split
  hooks of `check-splits-scale.sh`, the clone destination of
  `check-split-git-clone.sh` and the four packaging guards of
  `check-packaging-no-host-writes.sh`. Those take what they check out of the
  generated tool and run it in a sandbox; the rest of a build, and the install
  itself, still needs root. `check-build-capture.sh` does assemble a whole `.nho`
  from a split, but it does not run a build end to end: "the same package builds
  the same bytes before and after a performance fix" is still asserted by reading
  the code, not by running it. `check-source-index-build.sh` exercises the
  source-materialisation helper with a clone stub, not a full `nhopkg -C` run.
- **`nhopkg-src`**, beyond `--validate`'s split handling and the local-index
  commands of `check-source-index-client.sh`. `--init`, `--createpackage` and
  `--buildpackage` still have no dedicated test.
- **Package hooks inside a chroot.** The prelude that gives `npostinstall` and
  `npostremove` the target's config and `libnhopkg` is only verified statically
  (syntax, `@prefix@` substitution, invocation from both hooks). Running it
  needs root and a real `.nho` with hooks.

## Adding a test

1. Put it in `check-<what-it-checks>.sh` and source `lib.sh`.
2. `clean_workspace`, `ensure_build`, `setup_tool clean`, then generate packages
   with `make-packages.sh` if you need them. Use `setup_signing_crypto clean`
   instead of `write_crypto_stub` when the crypto code itself is under test.
3. Use the assertions (`assert_status`, `assert_contains`, `assert_in_list`,
   `assert_file`, ...) and end with `exit "$(t_summary)"`.
4. Run it. Then make sure it fails when it should: break the tool, or use a
   mutant, and check that the test notices.
