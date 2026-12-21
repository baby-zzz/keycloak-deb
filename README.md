# keycloak-deb

Debian/Ubuntu package `keycloak` (`Architecture: all`) built from the **official Keycloak release tarball**, published through Baby Zzz's signed APT repository (https://github.com/baby-zzz/apt, https://baby-zzz.github.io/apt/).

- Version `<upstream>-1babyzzz<N>`, e.g. `26.8.3-1babyzzz1`.
- Installs the release into `/opt/keycloak` (user and group `keycloak`, `/opt/keycloak/data` 0750), the hardened unit `/usr/lib/systemd/system/keycloak.service`, and `/usr/sbin/keycloak-build`.
- Depends on a Java 21 runtime (`openjdk-21-jre-headless | java21-runtime-headless`).
- **Never builds, starts, restarts or enables Keycloak**, on install or upgrade. Every Keycloak upgrade migrates the database one way, so a person does it, with a database dump first. After an install or upgrade `/opt/keycloak/needs-build` exists and the unit refuses to start until `keycloak-build` has run (it runs `kc.sh build` as user `keycloak` with the host's `conf/keycloak.conf`).
- Optional, generic add-on mechanism (provider jars, themes from a URL the host chooses): see "Add-ons (extensions.d)" below. Opt-in: no conf file, no add-on.
- Host files stay on upgrade: `conf/keycloak.conf` and `conf/cache-ispn.xml` are not in the package (stock files: `conf/*.dist`); `providers/`, `themes/`, `conf/truststores/` and `data/` hold the host's own files, which the package does not own.
- Full operating notes (upgrade, rollback, adopting a hand-unpacked `/opt/keycloak`, the hold): [`packaging/README.Debian`](packaging/README.Debian), installed as `/usr/share/doc/keycloak/README.Debian`.

## How it is built

Workflow `build`: daily 02:29 UTC, or manually (inputs `version`, `revision`).

1. `scripts/latest.sh` takes the newest published (not draft, not pre-release) `keycloak/keycloak` release in the series `KEYCLOAK_SERIES` of `config.env` (now `26.8`). Patch releases inside the series are built automatically; **a new minor or major needs a person to change that setting** (and the manual `version` input is refused outside the series).
2. `scripts/fetch-verify.sh` downloads `keycloak-<v>.tar.gz`, `.sha1` and `.asc` from the GitHub release and fails closed unless **both** checks pass.
   - the sha1 equals the value Keycloak publishes next to the tarball;
   - the detached signature verifies against the pinned key `861A B50E 8CC6 611F B6BC 01A6 B8F1 2EA2 6FD6 EEBA` (`Keycloak Bot <keycloak.bot@gmail.com>`, `keys/`; `gpgv`, and the signer's primary fingerprint must be the pinned one).
3. `scripts/build.sh` packages it, `scripts/test-install.sh` tests it in a clean `ubuntu:26.04` container on amd64 and arm64 runners (below), the `release` job publishes a GitHub release with the `.deb`, `SHA256SUMS`, the upstream `.sha1` and `.asc`, and its last step sends `repository_dispatch` `package-released` to `baby-zzz/apt` (secret `APT_DISPATCH_TOKEN`, read by that step only; the build and test jobs hold no secret).

**About upstream's checksum and signature.** Keycloak publishes a `.sha1` and `.md5` next to each tarball, from the same GitHub release as the tarball, so a checksum alone proves nothing against a compromised release. It also attaches a detached `.asc` signed by the "Keycloak Bot" key. We found no page on keycloak.org or in the repository that names that key's fingerprint, so our pin is **trust on first use** (the key was fetched by fingerprint from keyserver.ubuntu.com on 2026-12-21, and signs the 26.8.3 release). The key expires 2027-02-11: when upstream extends or rotates it, builds fail closed until someone updates `keys/` on purpose.

## Tests (every build, both architectures)

In a clean `ubuntu:26.04` container: a first install over an `/opt/keycloak` that no package owns is refused; `apt-get install` pulls Java; user, group, `data` (keycloak:keycloak 0750), ownership, unit file (no host names) and `keycloak.conf.dist` are present; with a host `conf/keycloak.conf` (`db=dev-file`), a provider jar and a theme, `keycloak-build` (`kc.sh build`) succeeds; an upgrade from the previous package release (or, for the first release, over itself) keeps the modified `conf/keycloak.conf`, the provider jar and the theme and sets the build marker; `keycloak-build` succeeds again, `kc.sh --version` shows the version, nothing is running. Then `scripts/test-extensions.sh` tests the add-on mechanism: a `file://` add-on (dry run, install, status, no-op, repair), refusals that change nothing (wrong sha256, wrong `built_for`, a MANIFEST that differs, path traversal, absolute, symlink, hard link, device and unknown top-level entries, bad URLs, a conf writable by others), a second version replacing the first, an add-on never overwriting another's file, **https** against a local server with a self-signed certificate (trusted through `CURL_CA_BUNDLE`; it also checks that curl is run with `-H @file`, `--proto =https,file` and `--fail`, and that the token and the URL's query appear neither on its command line nor in the log), a package reinstall leaving add-ons alone, the `keycloak-build` warning, and a removed conf removing its files.

## Add-ons (extensions.d)

Optional add-ons (provider jars and themes) can be installed **by the host's own choice**. The package ships only the mechanism: the empty directory `/etc/keycloak/extensions.d/`, `/usr/sbin/keycloak-extensions` and the state directory `/var/lib/keycloak-extensions/`. With no file in `extensions.d`, no add-on exists. The package never writes into `extensions.d`.

**One conf per add-on**, `/etc/keycloak/extensions.d/<name>.conf`, owned by root and not writable by others (0644), `key=value` lines, `#` comments:

| key | |
|---|---|
| `name=<name>` | `[a-z0-9-]+`, must equal the file's base name |
| `url=` | `https://...` (no user info, no redirects followed) or `file:///absolute/path`; nothing else |
| `sha256=<64 hex>` | required: the tarball's checksum |
| `built_for=<keycloak version>` | required, e.g. `26.8.4`; must equal the installed version (`/opt/keycloak/version.txt`) |
| `credentials=<path>` | optional: a root-only (0600) file holding **one** HTTP header line such as `Authorization: Bearer ...`, sent only with https downloads. It goes to curl as `-H @file`, never on a command line, and is never logged. A URL is logged without its query string |

**Tarball layout** (`.tar.gz`): `MANIFEST` (`name=`, `built-for=`, `commit=`, then one `<sha256>  <path>` line per file), `providers/*.jar`, `themes/<theme>/...`. Nothing else at the top level. Before anything is extracted, entries that are absolute, contain `..`, are not plain files or directories (symlinks, hard links, devices), or use characters other than letters, digits and `. _ @ + -` are refused. Every file must be in the MANIFEST and match its sha256.

**Commands** (root only; a lock keeps two runs from overlapping; output goes to stdout and the journal, never secrets):

- `keycloak-extensions sync [--restart] [--dry-run]`. For each conf in name order: download into `/var/cache/keycloak-extensions/<sha256>.tar.gz` (kept if its hash matches; curl `--fail --proto =https,file`), verify the sha256, refuse when `built_for` or the MANIFEST's `built-for` differs from the installed version or the MANIFEST's name from the conf's, verify every file, then install `providers/*.jar` into `/opt/keycloak/providers/` and `themes/<theme>/` into `/opt/keycloak/themes/<theme>/` (owner keycloak), removing the files the add-on's previous version installed (tracked in `/var/lib/keycloak-extensions/<name>.list`). A file that another add-on's list owns is never overwritten. An add-on whose conf was removed has its listed files removed. Everything is validated and staged first; the files are swapped at the end, and any failure (including a failing `keycloak-build`) puts the previous files back and exits non-zero. If anything changed it runs `keycloak-build` once. Keycloak must be stopped (or use `--restart`, which stops it, builds, restarts it and waits up to 180 s for `http://127.0.0.1:8080/realms/master/.well-known/openid-configuration`; it restarts only when something changed). `--dry-run` downloads and checks (the cache is the only thing written) and prints the plan.
- `keycloak-extensions status`: per add-on its name, sha256, `built_for`, commit and whether the installed files match the MANIFEST (`files=ok(n)` or `mismatch(...)`, exit 1 on a mismatch). It also shows a changed conf not yet synced and add-ons whose conf was removed.

**Why an apt upgrade never changes add-ons.** The package owns none of these files and never runs `sync`. An upgrade replaces the release in `/opt/keycloak` and sets `needs-build`; `providers/`, `themes/`, `extensions.d/` and the lists stay as they are, so the same add-ons stay installed until the maintainer publishes a new add-on tarball and edits the conf (new `url`, `sha256`, `built_for`), then runs `sync`. Because an add-on is built for one Keycloak version, `keycloak-build` prints a warning (without failing) for every conf whose `built_for` differs from the version just installed.

## Hold it back from unattended upgrades (recommended on every host)

`/etc/apt/preferences.d/keycloak-hold`: the repository may offer it, nothing else sneaks in:

```
Package: keycloak
Pin: origin baby-zzz.github.io
Pin-Priority: 1001
```

`/etc/apt/apt.conf.d/52unattended-upgrades-keycloak`:

```
Unattended-Upgrade::Package-Blacklist { "keycloak"; };
```

Optionally `apt-mark hold keycloak` (a manual `apt-get upgrade` then skips it too). `nodejs` and `ffmpeg-babyzzz` may update unattended; `keycloak` must not.

## Licence

Keycloak is Apache-2.0 (`/usr/share/doc/keycloak/copyright`). The scripts and workflow here: MIT.
