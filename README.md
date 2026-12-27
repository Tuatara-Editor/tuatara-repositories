# tuatara-repositories

The package repositories of [Tuatara](https://github.com/Tuatara-Editor/tuatara),
so that `dnf upgrade`, `apt upgrade` and `pacman -Syu` find a new version. They
hold the packages of the newest release, made by Tuatara's release workflow;
nothing is built again here. Tuatara's README has each system's commands.

|          | Systems                     | Processors       |
|----------|-----------------------------|------------------|
| `rpm/`   | Fedora 44 and newer         | x86_64, aarch64  |
| `deb/`   | Ubuntu 26.04 and newer      | amd64, arm64     |
| `arch/`  | Arch and those built on it  | x86_64           |

They are served from <https://tuatara-editor.github.io/tuatara-repositories>.
Fingerprint of the signing key: `@FINGERPRINT@`

## How they are made

`update.sh` takes the newest release published (pre-releases too until 1.0),
and each package only when it matches the release's `SHA256SUMS` and GitHub's
build record says that Tuatara's release workflow built it from that version's
tag. It signs the Fedora and Arch packages and the three lists, checks every
signature with the public key alone, and makes the site whole. An older release
never replaces a newer one unless asked to.

The workflow `Publish` runs it every six hours and by hand, and replaces the
site in one step. The packages are never in git. The Fedora and Arch packages
carry this key's signature, so they differ from the release's files by it;
check a download from the releases page as Tuatara's README says.

After publishing a release, *Actions, Publish, Run workflow* puts it here at
once. To withdraw a bad release, delete it or mark it a draft in Tuatara, then
run the workflow with *force* ticked. Systems that have the newer version keep
it until a higher one is published.

GitHub turns a scheduled workflow off after 60 days with nothing happening in
the repository, and sends mail first; turn it on again on the Actions page.

By hand, with `curl`, `python3`, `gh` and `podman`:

```sh
SIGNING_KEY="$(cat signing-subkey.asc)" ./update.sh work
```

## The signing key

A key for these repositories alone. The primary key, which only certifies,
stays offline; GitHub holds a signing subkey that ends after two years. Both
are Ed25519 (OpenPGP version 4), which dnf, apt and pacman all take.

**Making it**, on a machine you trust, `DIR` on an offline medium:

```sh
./new-key.sh new DIR
gh secret set SIGNING_KEY --env signing --repo Tuatara-Editor/tuatara-repositories < DIR/signing-subkey.asc
rm DIR/signing-subkey.asc
git add tuatara-repositories.asc    # then commit and push
```

It asks for a passphrase for the offline key. The exported subkey has none:
GitHub's secret is what guards it. Write the fingerprint it prints in place of
`@FINGERPRINT@` here and in Tuatara's README and manual.

**Renewing it**, when the workflow fails saying that the subkey ends soon (90
days before):

```sh
./new-key.sh renew DIR
git commit -m "Renew the signing subkey" tuatara-repositories.asc && git push
```

The secret stays as it is. The next run publishes the new public key, and
everyone who added the repository has to fetch it again before the old end
date, so say so in the release notes.

**If the subkey is stolen**, revoke it and make another, on the offline medium
(`export` asks for the passphrase and then for a new one, which is left empty,
since GitHub cannot type one):

```sh
gpg --homedir DIR --edit-key @FINGERPRINT@
#   key 1, revkey, then addkey (ECC sign only, Curve 25519, 2y), save
./new-key.sh export DIR
gh secret set SIGNING_KEY --env signing --repo Tuatara-Editor/tuatara-repositories < DIR/signing-subkey.asc
rm DIR/signing-subkey.asc
git commit -m "Replace the signing subkey" tuatara-repositories.asc && git push
```

Run the workflow, and tell people to fetch the key again: until they do, a
system still trusts what the stolen subkey signs.

**If the primary key is stolen or lost**, make a new one with `./new-key.sh new`
and publish the new fingerprint. Everyone adds the repository again.

## Setting the repository up on GitHub

1. Make `Tuatara-Editor/tuatara-repositories`, public and empty.
2. *Settings, Environments*: make `signing`, its deployment branches limited to
   `main`.
3. Make the key (above), which gives the environment its secret. Write the
   fingerprint into this file and commit it with the public key.
4. *Settings, Pages*: the source is *GitHub Actions*.
5. Push `main`. Protect it as Tuatara's is protected, and in the environment
   `github-pages` keep the deployment branch `main`.
6. *Actions, Publish, Run workflow*.

## Licence

The scripts are under the GNU General Public License, version 3 or later
(`LICENSE`). The packages carry their own licences.
