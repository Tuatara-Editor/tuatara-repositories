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
to the last step alone. The file the subkey was left in was deleted once GitHub
had it, so `./new-key.sh export DIR` comes first, which writes it again:

```sh
./update.sh fetch work && ./update.sh tools &&
  SIGNING_KEY="$(cat /run/user/$UID/tuatara-subkey.*/signing-subkey.asc)" ./update.sh make work
```

`./test.sh` checks the scripts with keys made for the purpose, needing no
network; `./test.sh make` also makes and signs small packages in containers;
`./test.sh docs FILE...` runs the key lines of Tuatara's README or manual, and
with `podman` has apt, rpm and pacman judge what they put in place.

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
```

The public key is then committed as step 9 below says.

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
git commit -s -S -m "Renew the signing subkey" tuatara-repositories.asc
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

The pull request with a new key passes its checks with a warning that Tuatara's
README names another fingerprint. Once it is merged, `Tests` on `main` fails
until that README has the new one: change it straight after.

`./new-key.sh export DIR` writes the signing subkey out again, should GitHub's
secret need to be set anew.

## Setting the repository up on GitHub

Whoever changes `main` here has the signing key, and whoever makes a version
tag in Tuatara starts a release. Protect both before there is a secret. Steps
marked *you* need your signing key, your passphrase or the offline medium; the
others are `gh` commands, run as an owner of the organisation, each followed by
the one that shows the setting took. Run them in this order, in this shell:

```sh
repo=Tuatara-Editor/tuatara-repositories
```

**1. Version tags in Tuatara** are made, moved and deleted by owners alone.

```sh
gh api --method POST repos/Tuatara-Editor/tuatara/rulesets --input - <<'END'
{
  "name": "version tags",
  "target": "tag",
  "enforcement": "active",
  "bypass_actors": [{"actor_type": "OrganizationAdmin", "bypass_mode": "always"}],
  "conditions": {"ref_name": {"include": ["refs/tags/*.*"], "exclude": []}},
  "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}]
}
END
id=$(gh api repos/Tuatara-Editor/tuatara/rulesets --jq '.[] | select(.name == "version tags") | .id')
gh api repos/Tuatara-Editor/tuatara/rulesets/$id \
  --jq '{target, enforcement, conditions, rules: [.rules[].type], bypass: [.bypass_actors[].actor_type]}'
```

**2. The repository**, public and empty, with no one else able to write to it.
The second command names those who can.

```sh
gh repo create $repo --public --description "Tuatara's repositories for dnf, apt and pacman"
gh repo view $repo --json visibility,isEmpty
gh api repos/$repo/collaborators --jq '.[] | "\(.login) \(.role_name)"'
```

**3. Actions:** GitHub's own and those of this organisation alone, which need no
naming, pinned to a full commit, with a token that only reads.

```sh
gh api --method PUT repos/$repo/actions/permissions --input - <<'END'
{"enabled": true, "allowed_actions": "selected", "sha_pinning_required": true}
END
gh api --method PUT repos/$repo/actions/permissions/selected-actions --input - <<'END'
{"github_owned_allowed": true, "verified_allowed": false, "patterns_allowed": []}
END
gh api --method PUT repos/$repo/actions/permissions/workflow --input - <<'END'
{"default_workflow_permissions": "read", "can_approve_pull_request_reviews": false}
END
gh api repos/$repo/actions/permissions
gh api repos/$repo/actions/permissions/selected-actions
gh api repos/$repo/actions/permissions/workflow
```

**4. *You:* sign the commits and push `main`,** then turn `Publish` off until
there is a key; else it fails every six hours, with mail, which does no harm. GitHub
may need a minute before it knows the workflow: repeat the line that turns it
off until the list says so. Go on when the first run of `Tests` has passed.

```sh
git rebase --root --exec 'git commit --amend --no-edit -S'
git remote add origin git@github.com:$repo.git
git push -u origin main
gh workflow disable publish.yml --repo $repo
gh api repos/$repo/commits --jq '.[] | "\(.commit.verification.verified) \(.commit.message | split("\n")[0])"'
gh workflow list --all --repo $repo
gh run list --repo $repo --workflow tests.yml --limit 1
```

**5. Rules for `main`:** a pull request whose three checks have passed, signed
commits, no force push and no deletion. It asks for no approval: one person
keeps this project, and nobody can approve their own pull request.

```sh
gh api --method POST repos/$repo/rulesets --input - <<'END'
{
  "name": "main",
  "target": "branch",
  "enforcement": "active",
  "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "required_linear_history"},
    {"type": "required_signatures"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": 0,
      "dismiss_stale_reviews_on_push": false,
      "require_code_owner_review": false,
      "require_last_push_approval": false,
      "required_review_thread_resolution": false,
      "allowed_merge_methods": ["squash"]}},
    {"type": "required_status_checks", "parameters": {
      "strict_required_status_checks_policy": false,
      "required_status_checks": [
        {"context": "author / author"},
        {"context": "sign-off / sign-off"},
        {"context": "The scripts"}]}}
  ]
}
END
gh api repos/$repo/rules/branches/main --jq '.[] | {type, parameters}'
```

**6. The environment `signing`,** which only `main` may use.

```sh
gh api --method PUT repos/$repo/environments/signing --input - <<'END'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
END
gh api --method POST repos/$repo/environments/signing/deployment-branch-policies --input - <<'END'
{"name": "main", "type": "branch"}
END
gh api repos/$repo/environments/signing --jq .deployment_branch_policy
gh api repos/$repo/environments/signing/deployment-branch-policies --jq '[.branch_policies[].name]'
```

**7. Pages,** served by the workflow, from `main` alone. An answer that the
branch is there already is fine.

```sh
gh api --method POST repos/$repo/pages --input - <<'END'
{"build_type": "workflow"}
END
gh api --method PUT repos/$repo/environments/github-pages --input - <<'END'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
END
gh api --method POST repos/$repo/environments/github-pages/deployment-branch-policies --input - <<'END'
{"name": "main", "type": "branch"}
END
gh api repos/$repo/pages --jq .build_type
gh api repos/$repo/environments/github-pages/deployment-branch-policies --jq '[.branch_policies[].name]'
```

**8. *You:* make the key** (*The signing key*, above), type its passphrase, give
GitHub the subkey, and put the second copy and the revocation certificate away.

```sh
./new-key.sh new DIR
gh secret set SIGNING_KEY --env signing --repo $repo < FILE
gh secret list --env signing --repo $repo
rm -r "$(dirname FILE)"
```

**9. *You:* commit the public key,** with the fingerprint written for
`@FINGERPRINT@` in this file, by a pull request, signed. The checks take a
moment to begin: repeat from `gh pr checks` when it says that there are none.
If GitHub refuses the push to `main`, squash the pull request there.

```sh
git switch -c key &&
  git add tuatara-repositories.asc README.md &&
  git commit -s -S -m "Add the repositories' public key" &&
  git push -u origin key && gh pr create --fill
gh pr checks --watch && git push origin key:main
gh pr view key --json state --jq .state
git switch main && git pull
```

**10. Publish,** and see the version served once the run has ended. Look first
that the run listed is the one just begun; it takes a moment to be there.

```sh
gh workflow enable publish.yml --repo $repo
gh workflow run publish.yml --repo $repo
gh run list --repo $repo --workflow publish.yml --limit 2
gh run watch --repo $repo "$(gh run list --repo $repo --workflow publish.yml --limit 1 --json databaseId \
  --jq '.[0].databaseId')"
curl -fsS https://tuatara-editor.github.io/tuatara-repositories/version
```

**11. *You:* Tuatara's README and manual.** Write the fingerprint in place of
`@FINGERPRINT@` in both and publish them by a signed pull request there, not
before the site is served. This shows that none is left:

```sh
for file in README.org doc/manual/20-making-it-your-own.org; do
  curl -fsS https://raw.githubusercontent.com/Tuatara-Editor/tuatara/main/$file | grep -c @FINGERPRINT@
done
```

## Licence

The scripts are under the GNU General Public License, version 3 or later
(`LICENSE`). The packages carry their own licences.
