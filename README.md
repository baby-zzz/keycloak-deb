# keycloak-deb

Debian/Ubuntu package `keycloak` (`Architecture: all`) built from the **official Keycloak release tarball**, published through Baby Zzz's signed APT repository (https://github.com/baby-zzz/apt, https://baby-zzz.github.io/apt/).

- Version `<upstream>-1babyzzz<N>`, e.g. `26.8.3-1babyzzz1`.
- Installs the release into `/opt/keycloak` (user and group `keycloak`, `/opt/keycloak/data` 0750), the hardened unit `/usr/lib/systemd/system/keycloak.service`, and `/usr/sbin/keycloak-build`.
- Depends on a Java 21 runtime (`openjdk-21-jre-headless | java21-runtime-headless`).
- **Never builds, starts, restarts or enables Keycloak**, on install or upgrade. Every Keycloak upgrade migrates the database one way, so a person does it, with a database dump first. After an install or upgrade `/opt/keycloak/needs-build` exists and the unit refuses to start until `keycloak-build` has run (it runs `kc.sh build` as user `keycloak` with the host's `conf/keycloak.conf`).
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

In a clean `ubuntu:26.04` container: a first install over an `/opt/keycloak` that no package owns is refused; `apt-get install` pulls Java; user, group, `data` (keycloak:keycloak 0750), ownership, unit file (no host names) and `keycloak.conf.dist` are present; with a host `conf/keycloak.conf` (`db=dev-file`), a provider jar and a theme, `keycloak-build` (`kc.sh build`) succeeds; an upgrade from the previous package release (or, for the first release, over itself) keeps the modified `conf/keycloak.conf`, the provider jar and the theme and sets the build marker; `keycloak-build` succeeds again, `kc.sh --version` shows the version, nothing is running.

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
