# tuatara-repositories

The package repositories of
[Tuatara](https://github.com/Tuatara-Editor/tuatara), so that `dnf upgrade`,
`apt upgrade` and `pacman -Syu` find a new version. They hold the packages of
the newest release, made by Tuatara's release workflow; nothing is built again
here. Tuatara's README has each system's commands.

|          | Systems                     | Processors       |
|----------|-----------------------------|------------------|
| `rpm/`   | Fedora 44 and newer         | x86_64, aarch64  |
| `deb/`   | Ubuntu 26.04 and newer      | amd64, arm64     |
| `arch/`  | Arch and those built on it  | x86_64           |

They are served from <https://tuatara-editor.github.io/tuatara-repositories>.
Fingerprint of the signing key: `@FINGERPRINT@`

## How they are made

`update.sh` takes the newest release published (pre-releases too until 1.0) only
when the version's tag is signed with the key in `tuatara-release-signer.asc`,
and each package only when it matches the release's `SHA256SUMS` and GitHub's
build record says that Tuatara's release workflow built it from the commit that
tag signs. It signs the Fedora and Arch packages and the three lists, checks
every signature with the public key alone, and makes the site whole. An older
release never replaces a newer one unless asked to.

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

By hand, with `curl`, `python3`, `gpg`, `gh` and `podman`, the key being given
to the last step alone:

```sh
./update.sh fetch work && ./update.sh tools &&
  SIGNING_KEY="$(cat /run/user/$UID/tuatara-subkey.*/signing-subkey.asc)" ./update.sh make work
```

`./test.sh` checks the scripts with keys made for the purpose, needing no
network; `./test.sh make` also makes and signs small packages in containers;
`./test.sh docs FILE...` runs the key lines of Tuatara's README or manual.

`tuatara-release-signer.asc` is the public key Tuatara's tags are signed with,
as its manual's chapter 19 gives it (from <https://github.com/YardQuit.gpg>,
fingerprint `9938 B239 826B 8623 8AF8 FCD8 174D 492D DF3F 6B9D`). When that key
changes, commit the new one here.

## The signing key

A key for these repositories alone. The primary key, which only certifies,
stays offline; GitHub holds a signing subkey that ends after two years. Both
are Ed25519 (OpenPGP version 4), which dnf, apt and pacman all take.

**Making it**, on a machine you trust, `DIR` on an offline medium (after the
repository and its protection are set up, below):

```sh
./new-key.sh new DIR
```

It makes the key in memory, asks for a passphrase for the offline key, and
copies it to `DIR` only when every part of it is under one. It says where, in
memory, it left the signing subkey without a passphrase, which GitHub cannot
type. Give that to GitHub and delete it:

```sh
gh secret set SIGNING_KEY --env signing --repo Tuatara-Editor/tuatara-repositories < FILE
rm -r "$(dirname FILE)"
git add tuatara-repositories.asc    # then commit, signed, on a branch and open a pull request
```

Keep a second copy of `DIR` somewhere else, and move the revocation certificate
in `DIR/openpgp-revocs.d` to a third place: whoever holds it can revoke the
key, and without the key it is how you do. Write the fingerprint the script
prints in place of `@FINGERPRINT@` here and in Tuatara's README and manual.
`gpgcheck=1` in the Fedora lines there must stay: it is what keeps a package
signed by a revoked key from being installed.

**Renewing it**, when the workflow fails saying that the subkey ends soon (90
days before):

```sh
./new-key.sh renew DIR
git switch -c renew
git commit -m "Renew the signing subkey" tuatara-repositories.asc
git push -u origin renew && gh pr create --fill
```

The secret stays as it is. The next run publishes the new public key, and
everyone who added the repository has to fetch it again before the old end
date, so say so in the release notes.

**If the key is stolen, the subkey alone or all of it, or is lost**, make a new
one. Do not replace the subkey under the same primary: dnf goes on accepting
lists signed by a revoked subkey.

1. Delete the secret `SIGNING_KEY` on GitHub.
2. `./new-key.sh new NEW-DIR`, give GitHub the new subkey, and commit the new
   public key and fingerprint.
3. Publish the old key revoked (import its revocation certificate into `DIR`,
   after removing the colon the file says to remove, then
   `gpg --homedir DIR --armor --export`), so that others can see it.
4. Tell everyone, in the release notes and the README, to remove the
   repository as Tuatara's README says, every line of it, and add it again.

`./new-key.sh export DIR` writes the signing subkey out again, should GitHub's
secret need to be set anew.

## Setting the repository up on GitHub

Whoever changes `main` here has the signing key, and whoever makes a version
tag in Tuatara starts a release. Protect both before there is a secret.

1. In `Tuatara-Editor/tuatara`, *Settings, Rules*: a tag ruleset for `*.*`
   (version tags) restricting creation, update and deletion to administrators.
2. Make `Tuatara-Editor/tuatara-repositories`, public and empty, and give no one
   else write access to it.
3. There, *Settings, Actions, General*: allow actions of GitHub and of the
   organisation only, require them to be pinned to a full commit, and give the
   workflow token read access only.
4. Push `main`. *Settings, Rules*: a ruleset for `main` requiring a pull
   request, signed commits and no force push or deletion.
5. *Settings, Environments*: make `signing`, its deployment branches limited to
   `main`.
6. *Settings, Pages*: the source is *GitHub Actions*. In the environment
   `github-pages` that this makes, keep the deployment branch `main`.
7. Only now make the key (above), which gives the environment its secret, and
   commit the public key and the fingerprint by a pull request.
8. *Actions, Publish, Run workflow*.

## Licence

The scripts are under the GNU General Public License, version 3 or later
(`LICENSE`). The packages carry their own licences.
