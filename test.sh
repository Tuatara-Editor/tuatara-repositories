#!/usr/bin/env bash
# test.sh --- Check the scripts of these repositories, with keys made for the run.
# Copyright (C) 2026 Michael A Jones.  GPL-3.0-or-later; see LICENSE.
# Usage: ./test.sh               the refusals of update.sh and new-key.sh and the pages that tell of them;
#                                needs gpg and python3, no network: GitHub, the site and gh are stood in for
#        ./test.sh make          small packages made, signed and checked in containers (podman, and the
#                                network for the tools)
#        ./test.sh docs FILE...  the key lines of Tuatara's README or manual, run as they are written
# SUBJECT is the directory holding the scripts tried, this one unless set.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
subject="${SUBJECT:-$here}"
T="$(mktemp -d /tmp/tr.XXXXXX)"
passed=0 failed=0
project=repos/Tuatara-Editor/tuatara

cleanup() {
  local home
  while IFS= read -r home; do
    GNUPGHOME="$home" gpgconf --kill gpg-agent 2>/dev/null || true
  done < <(find "$T" -type d -name private-keys-v1.d -printf '%h\n' 2>/dev/null)
  rm -rf "$T" 2>/dev/null || true
}
trap cleanup EXIT
# no test may touch the keyring of whoever runs it
export GNUPGHOME="$T/no-keyring"
mkdir -m 700 "$GNUPGHOME"

# passes WHAT COMMAND...  the command succeeds
passes() {
  local what="$1" status=0
  shift
  ("$@") > "$T/out" 2>&1 || status=$?
  if [ "$status" = 0 ]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAILED: $what"
    tail -n 5 "$T/out" | sed 's/^/    /'
  fi
}

# refused WHAT WORDS COMMAND...  the command fails and says WORDS
refused() {
  local what="$1" words="$2" status=0
  shift 2
  ("$@") > "$T/out" 2>&1 || status=$?
  if [ "$status" = 0 ]; then
    failed=$((failed + 1))
    echo "FAILED (not refused): $what"
  elif grep -qF -- "$words" "$T/out"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAILED (refused for something else): $what"
    tail -n 5 "$T/out" | sed 's/^/    /'
  fi
}

# key NAME [END [MADE]]  a key in $T/keys/NAME: a primary that certifies and signs, and a signing subkey,
# ending after END (the primary after PRIMARY), made at the time MADE
key() {
  make_key "$@" 2> "$T/key.log" || { cat "$T/key.log" >&2; exit 1; }
}

make_key() {
  local home="$T/keys/$1" fpr
  mkdir -p "$T/keys"
  mkdir -m 700 "$home"
  GNUPGHOME="$home" gpg -q --batch --pinentry-mode loopback --passphrase '' ${3:+--faked-system-time "$3"} \
    --quick-generate-key "$1" ed25519 cert,sign "${4:-${2:-never}}"
  fpr="$(fingerprint_of "$home")"
  GNUPGHOME="$home" gpg -q --batch --pinentry-mode loopback --passphrase '' ${3:+--faked-system-time "$3"} \
    --quick-add-key "$fpr" ed25519 sign "${2:-2y}"
  GNUPGHOME="$home" gpg -q --batch --armor --export > "$T/keys/$1.asc"
  GNUPGHOME="$home" gpg -q --batch --armor --export-secret-subkeys > "$T/keys/$1.secret"
}

fingerprint_of() {
  GNUPGHOME="$1" gpg --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10; exit }'
}

# a copy of the scripts in $1, with the keys of the run as theirs
copy_subject() {
  mkdir -p "$1"
  cp "$subject/update.sh" "$subject/new-key.sh" "$1/"
  cp "$T/keys/repository.asc" "$1/tuatara-repositories.asc"
  cp "$T/keys/signer.asc" "$1/tuatara-release-signer.asc"
}

# ---- GitHub, the site and gh, stood in for --------------------------------

stand_ins() {
  mkdir -p "$T/bin"
  cat > "$T/bin/curl" <<'PY'
#!/usr/bin/env python3
import os, shutil, sys
args, out, code, url = sys.argv[1:], None, False, None
while args:
    a = args.pop(0)
    if a == "-o": out = args.pop(0)
    elif a == "-w": args.pop(0); code = True
    elif a == "--config": args.pop(0); sys.stdin.read()
    elif a in ("-H", "--proto", "--proto-redir", "--retry", "--connect-timeout", "--max-time"): args.pop(0)
    elif a.startswith("http"): url = a
fix = os.environ["FIX"]
site = os.environ.get("SITE_URL", "https://tuatara-editor.github.io/tuatara-repositories")
if url.startswith(site):
    if os.path.exists(fix + "/site-down"): sys.exit(7)
    path = fix + "/site/" + url[len(site) + 1:]
elif url.startswith("https://api.github.com/"):
    path = fix + "/api/" + url[len("https://api.github.com/"):].split("?")[0]
else:
    path = fix + "/dl/" + url.split("/releases/download/")[1]
error = os.path.exists(path + ".500")
if os.path.isfile(path) and not error:
    if out: shutil.copyfile(path, out)
    else: sys.stdout.buffer.write(open(path, "rb").read())
    if code: print("200", end="")
elif code:
    print("500" if error else "404", end="")
else:
    sys.exit(22)
PY
  # gh says yes only when asked for exactly the workflow, tag and commit the package was built from
  cat > "$T/bin/gh" <<'PY'
#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
def value(name):
    return args[args.index(name) + 1] if name in args else ""
version = value("--source-ref").split("/")[-1]
built = open(os.environ["FIX"] + "/built-from/" + version).read().strip()
workflow = "https://github.com/Tuatara-Editor/tuatara/.github/workflows/release.yml@refs/tags/" + version
good = (args[:2] == ["attestation", "verify"] and value("--repo") == "Tuatara-Editor/tuatara"
        and value("--cert-identity") == workflow and value("--source-ref") == "refs/tags/" + version
        and value("--source-digest") == built and "--deny-self-hosted-runners" in args
        and os.path.isfile(value("--bundle")) and b"forged" not in open(args[2], "rb").read())
sys.exit(0 if good else 1)
PY
  chmod +x "$T/bin/curl" "$T/bin/gh"
}

# tag VERSION COMMIT [SIGNER [NAMED]]  the signed tag of VERSION at COMMIT, naming itself NAMED
tag() {
  local version="$1" commit="$2" signer="${3:-signer}" named="${4:-$1}"
  mkdir -p "$FIX/api/$project/git/ref/tags" "$FIX/api/$project/git/tags"
  printf 'object %s\ntype commit\ntag %s\ntagger T <t@example.org> 0 +0000\n\nTuatara %s\n' \
    "$commit" "$named" "$named" > "$T/payload"
  rm -f "$T/payload.asc"
  GNUPGHOME="$T/keys/$signer" gpg -q --batch ${faked:+--faked-system-time "$faked"} --armor --detach-sign "$T/payload"
  tag_json "$version"
}

# the two answers of GitHub for the tag of version $1, from $T/payload and its signature, when there is one
tag_json() {
  python3 - "$FIX/api/$project/git" "$1" "$T" <<'PY'
import hashlib, json, os, sys
api, version, work = sys.argv[1:]
payload = open(work + "/payload").read()
signature = open(work + "/payload.asc").read() if os.path.exists(work + "/payload.asc") else None
obj = hashlib.sha1(payload.encode()).hexdigest()
reference = {"ref": "refs/tags/" + version, "object": {"type": "tag", "sha": obj}}
json.dump(reference, open(api + "/ref/tags/" + version, "w"))
json.dump({"verification": {"payload": payload, "signature": signature}}, open(api + "/tags/" + obj, "w"))
PY
}

packages() {
  local v="$1"
  printf '%s\n' "tuatara-$v-0.20260101gitabc.x86_64.rpm" "tuatara-$v-0.20260101gitabc.aarch64.rpm" \
    "tuatara_$v.git20260101.abc_amd64.deb" "tuatara_$v.git20260101.abc_arm64.deb" \
    "tuatara-$v.r20260101.gabc-1-x86_64.pkg.tar.zst"
}

sums() {
  local file
  while read -r file; do (cd "$FIX/dl/$1" && sha256sum "$file"); done < <(packages "$1") > "$FIX/dl/$1/SHA256SUMS"
}

# release VERSION  a release as GitHub has it, its tag signed and its packages built from the tagged commit
release() {
  local v="$1" commit file
  commit="$(printf '%s' "$v" | sha1sum | cut -c1-40)"
  mkdir -p "$FIX/dl/$v" "$FIX/built-from"
  while read -r file; do echo "$file" > "$FIX/dl/$v/$file"; done < <(packages "$v")
  echo '{}' > "$FIX/dl/$v/tuatara-$v.attestation.json"
  sums "$v"
  echo "$commit" > "$FIX/built-from/$v"
  tag "$v" "$commit"
}

# releases TAG[:draft|:pre]...  what GitHub lists
releases() {
  mkdir -p "$FIX/api/$project"
  python3 - "$@" > "$FIX/api/$project/releases" <<'PY'
import json, sys
print(json.dumps([{"tag_name": a.split(":")[0], "draft": a.endswith(":draft"), "prerelease": a.endswith(":pre")}
                  for a in sys.argv[1:]]))
PY
}

# a new world: release 0.90.77 published, nothing on the site; the scripts in $R
world() {
  FIX="$(mktemp -d "$T/world.XXXXXX")"
  R="$FIX/repo"
  mkdir "$FIX/site"
  export FIX
  copy_subject "$R"
  release 0.90.77
  releases 0.90.77:pre
}

fetch() {
  PATH="$T/bin:$PATH" GITHUB_TOKEN="" "$R/update.sh" fetch "$@" "$FIX/work"
}

published() {
  echo "$1" > "$FIX/site/version"
  cp "$R/tuatara-repositories.asc" "$FIX/site/"
}

fetched_all() {
  fetch "$@" && [ "$(cat "$FIX/work/packages/version")" = 0.90.77 ] &&
    [ "$(find "$FIX/work/packages" -type f | wc -l)" = 6 ]
}

nothing_new() {
  fetch && [ -f "$FIX/work/nothing-new" ] && [ ! -d "$FIX/work/packages" ]
}

# ---- fetch ----------------------------------------------------------------

test_tag() {
  local commit
  world
  commit="$(cat "$FIX/built-from/0.90.77")"
  passes "a signed tag and true packages are taken" fetched_all
  world; echo '{"ref":"refs/tags/0.90.77","object":{"type":"commit","sha":"'"$commit"'"}}' \
    > "$FIX/api/$project/git/ref/tags/0.90.77"
  refused "a tag without a signature of its own" "is not a signed tag" fetch
  world; rm "$T/payload.asc"; tag_json 0.90.77
  refused "an annotated tag not signed" "is not signed with the key" fetch
  world; tag 0.90.77 "$commit" other
  refused "a tag signed with another key" "is not signed with the key" fetch
  world; tag 0.90.77 "$commit" signer 0.90.76
  refused "an older version's signed tag under a newer name" "names another version" fetch
  world; sed -i "s/^object ./object 0/" "$T/payload"; tag_json 0.90.77
  refused "a tag changed after signing" "is not signed with the key" fetch
  world; cp "$T/keys/revoked.asc" "$R/tuatara-release-signer.asc"; tag 0.90.77 "$commit" revoked_before
  refused "a tag signed with a revoked key" "expired or is revoked" fetch
  world; cp "$T/keys/expired.asc" "$R/tuatara-release-signer.asc"
  faked='20200101T000000!' tag 0.90.77 "$commit" expired
  refused "a tag signed with a key that has ended" "expired or is revoked" fetch
  world; printf '%040d\n' 3 > "$FIX/built-from/0.90.77"
  refused "packages built from another commit than the tag signs" "build record does not vouch" fetch
}

test_files() {
  local first
  first="$(packages 0.90.77 | head -n 1)"
  world; echo changed >> "$FIX/dl/0.90.77/$first"
  refused "a package that does not match SHA256SUMS" "does not match SHA256SUMS" fetch
  world; echo forged >> "$FIX/dl/0.90.77/$first"; sums 0.90.77
  refused "a package the build record does not know" "build record does not vouch" fetch
  world; sed -i '/aarch64/d' "$FIX/dl/0.90.77/SHA256SUMS"
  refused "a package missing" "does not have one package" fetch
  world; sed -n '/aarch64.rpm/s/gitabc/gitdef/p' "$FIX/dl/0.90.77/SHA256SUMS" > "$T/more"
  cat "$T/more" >> "$FIX/dl/0.90.77/SHA256SUMS"
  refused "two packages of a kind" "does not have one package" fetch
  world; rm "$FIX/dl/0.90.77/SHA256SUMS"
  refused "no SHA256SUMS" "has no SHA256SUMS" fetch
  world; rm "$FIX/dl/0.90.77/tuatara-0.90.77.attestation.json"
  refused "no build record" "has no build record" fetch
}

test_order() {
  world; published 0.90.77; passes "the version and key on the site already" nothing_new
  world; published 0.90.77; echo old > "$FIX/site/tuatara-repositories.asc"
  passes "the same version under a renewed key is made again" fetched_all
  world; published 0.90.76; passes "a newer release replaces an older" fetched_all
  world; published 0.90.100; refused "an older release, by number and not by letter" "newer than 0.90.77" fetch
  world; published 0.90.100; passes "--force replaces a newer one" fetched_all --force
  world; touch "$FIX/site-down"; refused "a site that does not answer" "does not answer" fetch
  world; touch "$FIX/site/version.500"; refused "a site that answers with an error" "answered 500" fetch
  world; echo '1; rm -rf' > "$FIX/site/version"; refused "a version that is none" "does not hold a version" fetch
  world; releases 0.90.9:pre 0.90.77:pre 0.91.0:draft 1.1.0:pre nightly
  passes "the newest published, no draft and no pre-release from 1.0" fetched_all
  world; releases 0.91.0:draft; refused "no release published" "no release is published" fetch
  world; refused "a version given that is none" "is no version" fetch --release '../x'
}

# ---- the key in the signing step, the site, the key's end -----------------

load() {
  local home
  home="$(mktemp -d "$T/load.XXXXXX")"
  GNUPGHOME="$home" bash -c '. "$1"; load_key' _ "$R/update.sh" < "$1"
}

test_load_key() {
  world
  passes "the subkey of the public key" load "$T/keys/repository.secret"
  GNUPGHOME="$T/keys/repository" gpg -q --batch --armor --export-secret-keys > "$T/primary.secret"
  refused "the primary key in the secret" "holds the primary key" load "$T/primary.secret"
  refused "another key" "is not the key" load "$T/keys/other.secret"
  refused "no key at all" "is no key" load "$R/update.sh"
  cp "$T/keys/revoked.asc" "$R/tuatara-repositories.asc"
  refused "a revoked key" "has no subkey that signs" load "$T/keys/revoked.secret"
}

# a site as update.sh make leaves it, made of stand-ins
site() {
  local d="$FIX/made" file
  rm -rf "$d"
  mkdir -p "$d"/packages "$d"/site/{rpm/repodata,deb,arch/x86_64}
  echo 0.90.77 > "$d/packages/version"
  cp "$d/packages/version" "$d/site/version"
  cp "$R/tuatara-repositories.asc" "$d/site/"
  while read -r file; do echo "$file" > "$d/packages/$file"; done < <(packages 0.90.77)
  cp "$d"/packages/*.rpm "$d/site/rpm/"
  cp "$d"/packages/*.deb "$d/site/deb/"
  cp "$d"/packages/*.zst "$d/site/arch/x86_64/"
  touch "$d"/site/deb/{InRelease,Packages,Packages.gz} "$d"/site/rpm/repodata/repomd.xml{,.asc} \
    "$d"/site/rpm/repodata/"$(printf '%064d' 1)"-{primary,filelists,other}.xml.zst \
    "$d"/site/arch/x86_64/tuatara.{db,files}{,.sig}
  for file in "$d"/packages/*.zst; do touch "$d/site/arch/x86_64/${file##*/}.sig"; done
}

checked() {
  bash -c '. "$1"; check_site "$2"' _ "$R/update.sh" "$FIX/made"
}

test_site() {
  local deb
  world
  deb="$(packages 0.90.77 | grep amd64)"
  site; passes "the files expected" checked
  site; echo x > "$FIX/made/site/rpm/extra"; refused "a file not expected" "rpm/extra" checked
  site; echo x > "$FIX/made/site/.hidden"; refused "a hidden file" ".hidden" checked
  site; rm "$FIX/made/site/arch/x86_64/tuatara.db.sig"; refused "a signature missing" "tuatara.db.sig" checked
  site; ln -s /etc/hostname "$FIX/made/site/deb/link"; refused "a link" "no file" checked
  site; echo x >> "$FIX/made/site/deb/$deb"; refused "a package changed on the way" "not the file fetched" checked
  site; echo x > "$FIX/made/site/tuatara-repositories.asc"; refused "another public key" "public key" checked
  site; echo 1.0 > "$FIX/made/site/version"; refused "another version" "another version" checked
  site; cp "$T/keys/repository.secret" "$FIX/made/site/deb/Packages"
  refused "a private key in a list" "holds a private key" checked
}

key_end() {
  cp "$T/keys/$1.asc" "$R/tuatara-repositories.asc"
  "$R/update.sh" key-check
}

test_key_check() {
  world
  passes "a subkey with two years left" key_end repository
  key soon 30d
  refused "a subkey about to end" "renew it" key_end soon
  key endless
  GNUPGHOME="$T/keys/endless" gpg -q --batch --pinentry-mode loopback --passphrase '' \
    --quick-set-expire "$(fingerprint_of "$T/keys/endless")" 0 '*'
  GNUPGHOME="$T/keys/endless" gpg -q --batch --armor --export > "$T/keys/endless.asc"
  refused "a subkey without an end" "no end date" key_end endless
}

# ---- new-key.sh -----------------------------------------------------------

# window NAME OLD NEW  a passphrase window that types OLD when asked for a passphrase there is and NEW for a new
# one; with NEW "cancel" it is closed instead
window() {
  cat > "$T/bin/$1" <<PY
#!/usr/bin/env bash
echo "OK ready"
repeat=""
while read -r command rest; do
  case "\$command" in
    SETREPEAT) repeat=t; echo OK ;;
    GETPIN)
      answer="$2"
      if [ -n "\$repeat" ]; then answer="$3"; fi
      if [ "\$answer" = cancel ]; then echo "ERR 83886179 Operation cancelled <Pinentry>"; continue; fi
      if [ -n "\$repeat" ]; then echo "S PIN_REPEATED"; fi
      if [ -n "\$answer" ]; then echo "D \$answer"; fi
      repeat=""
      echo OK ;;
    BYE) echo OK; exit ;;
    *) echo OK ;;
  esac
done
PY
  chmod +x "$T/bin/$1"
}

new_key() {
  PINENTRY="$T/bin/$1" XDG_RUNTIME_DIR="$T/run" "$R/new-key.sh" "$2" "$3"
}

# the subkey export left in memory signs with no passphrase and holds no primary; gpg alone is the judge
good_subkey() {
  local file home
  file="$(echo "$T"/run/tuatara-subkey.*/signing-subkey.asc)"
  home="$(mktemp -d "$T/judge.XXXXXX")"
  GNUPGHOME="$home" gpg -q --batch --import "$file" &&
    echo | GNUPGHOME="$home" gpg --batch --pinentry-mode error --sign > /dev/null &&
    GNUPGHOME="$home" gpg --batch --with-colons --list-secret-keys |
      awk -F: '$1 == "sec" && $15 == "#" { stub = 1 } END { exit !stub }'
}

# no part of the key in the keyring $1 can be used without its passphrase, tried with gpg itself
locked() {
  local key
  key="$(fingerprint_of "$1")"
  GNUPGHOME="$1" gpgconf --kill gpg-agent
  if echo | GNUPGHOME="$1" gpg --batch --pinentry-mode loopback --passphrase '' --local-user "$key" --sign \
       > /dev/null; then
    echo "the subkey signs without a passphrase"
    return 1
  fi
  if GNUPGHOME="$1" gpg --batch --pinentry-mode loopback --passphrase '' --quick-add-uid "$key" probe; then
    echo "the primary key certifies without a passphrase"
    return 1
  fi
}

made_key() {
  new_key good new "$FIX/offline" && locked "$FIX/offline" && good_subkey &&
    [ "$(gpg --batch --with-colons --show-keys "$R/tuatara-repositories.asc" | grep -c '^pub')" = 1 ] &&
    [ ! -e "$FIX/offline/signing-subkey.asc" ] &&
    [ -z "$(find "$T/run" -name 'tuatara-key.*')" ]
}

# new with the window $1 fails, leaves nothing at DIR or in memory and the public key as it was
nothing_made() {
  local before status=0
  rm -rf "$T"/run/tuatara-*
  before="$(sha256sum < "$R/tuatara-repositories.asc")"
  new_key "$1" new "$FIX/offline" || status=$?
  if [ -e "$FIX/offline" ] || [ -n "$(find "$T/run" -name 'tuatara-*')" ] ||
     [ "$(sha256sum < "$R/tuatara-repositories.asc")" != "$before" ]; then
    echo "something was left"
    return 0
  fi
  return "$status"
}

# medium NAME COMMAND  a cp that does COMMAND, $to being where it was to copy to, when it copies into the new DIR
# shellcheck disable=SC2016  # the lines of the stand-in
medium() {
  mkdir -p "$T/$1"
  printf '#!/bin/sh\nfor to; do :; done\ncase "$to" in */offline/) %s ;; esac\nexec %s "$@"\n' \
    "$2" "$(command -v cp)" > "$T/$1/cp"
  chmod +x "$T/$1/cp"
}

# new, onto the medium $1
onto() {
  PATH="$T/$1:$PATH" new_key good new "$FIX/offline"
}

subkey_ends_in_two_years() {
  gpg --batch --with-colons --list-options show-unusable-subkeys --show-keys "$R/tuatara-repositories.asc" |
    awk -F: -v after=$(($(date +%s) + 725 * 86400)) '$1 == "sub" && $2 != "r" { n++; if ($7 < after) early = 1 }
                                                  END { exit !(n && !early) }'
}

renewed() {
  new_key good renew "$1" && subkey_ends_in_two_years
}

exported() {
  rm -rf "$T"/run/tuatara-subkey.*
  new_key "$1" export "$FIX/offline" && good_subkey
}

# shellcheck disable=SC2016
test_new_key() {
  world
  mkdir -m 700 "$T/run"
  window good secret secret
  window closed secret cancel
  window empty secret ""
  refused "the passphrase window closed" "nothing was made" nothing_made closed
  refused "an empty passphrase" "nothing was made" nothing_made empty
  medium swallows 'exit 0'
  refused "a medium that keeps nothing" "nothing was left there" onto swallows
  medium fails 'mkdir -p "$to/openpgp-revocs.d"; exit 1'
  refused "a medium that fills up" "" onto fails
  passes "nothing left on either medium" test ! -e "$FIX/offline"
  passes "a key made: locked on the medium, its subkey in memory" made_key
  refused "a directory that is there" "is there already" new_key good new "$FIX/offline"
  window strip secret ""
  passes "the secret written again from the locked key" exported strip
  window wrong wrong ""
  GNUPGHOME="$FIX/offline" gpgconf --kill gpg-agent
  refused "an export without the passphrase" "" exported wrong
  passes "no secret left by the export that failed" test -z "$(find "$T/run" -name 'tuatara-*')"
  window keep secret secret
  refused "an export that keeps the passphrase" "still has a passphrase" exported keep
  passes "renewed" renewed "$FIX/offline"

  # a key whose subkey ended long ago
  key stale 1d '20200101T000000!' never
  passes "an ended subkey renewed" renewed "$T/keys/stale"
  # gpg that changes nothing and reports success
  key idle 30d
  mkdir -p "$T/idle"
  printf '#!/bin/sh\ncase " $* " in *" --quick-set-expire "*) exit 0 ;; esac\nexec %s "$@"\n' \
    "$(command -v gpg)" > "$T/idle/gpg"
  chmod +x "$T/idle/gpg"
  refused "a renewal that changed nothing" "does not end two years from today" \
    env PATH="$T/idle:$PATH" XDG_RUNTIME_DIR="$T/run" "$R/new-key.sh" renew "$T/keys/idle"

  # one's own keyring, by another name of the same directory
  mkdir -p "$T/home/.gnupg"
  ln -sfn "$T/home" "$T/alias"
  refused "one's own keyring through a link" "not in your own keyring" \
    env HOME="$T/home" XDG_RUNTIME_DIR="$T/run" "$R/new-key.sh" export "$T/alias/.gnupg"
  refused "no memory to work in" "cannot be written" \
    env XDG_RUNTIME_DIR="$T/absent" "$R/new-key.sh" new "$FIX/never"
}

# ---- the pages ------------------------------------------------------------

# the line number of the first line of README.md holding $1
line_of() {
  grep -nF -- "$1" "$subject/README.md" | head -n 1 | cut -d: -f1
}

# shellcheck disable=SC2016  # the backquotes are those of the page
protected_before_the_secret() {
  local tags branch secret
  tags="$(line_of 'tag ruleset')" branch="$(line_of 'a ruleset for `main`')" secret="$(line_of 'Only now make the key')"
  [ -n "$tags" ] && [ -n "$branch" ] && [ -n "$secret" ] && [ "$tags" -lt "$secret" ] && [ "$branch" -lt "$secret" ]
}

# shellcheck disable=SC2016
test_pages() {
  passes "the setup protects the tags and main before there is a secret" protected_before_the_secret
  passes "a stolen key means a new primary" test -z "$(line_of revkey)"
  passes "gpgcheck=1 is said to stay" test -n "$(line_of '`gpgcheck=1` in the Fedora lines there must stay')"
  passes "a second copy and the revocation certificate" test -n "$(line_of 'openpgp-revocs.d')"
  passes "the committed signer is the one key the manual publishes" test \
    "$(gpg --batch --with-colons --show-keys "$subject/tuatara-release-signer.asc" |
         awk -F: '$1 == "pub" { p = 1; next } $1 == "fpr" && p { print $10; p = 0 }')" \
    = 9938B239826B86238AF8FCD8174D492DDF3F6B9D
}

# ---- the key lines of Tuatara's README or manual --------------------------

# the example blocks of the section on the repositories in the file $1, one file each in $2
blocks() {
  python3 - "$1" "$2" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
start = max(text.find("*** From the package repositories"), text.find("** Installing and updating Tuatara"))
if start < 0: sys.exit("no section on the repositories")
for number, block in enumerate(re.findall(r"#\+begin_example\n(.*?)#\+end_example", text[start:], re.S)):
    open("%s/block%02d" % (sys.argv[2], number), "w").write(block)
PY
}

# whether the block $1, run with /etc and its downloads in a place of their own, puts a key in place when the
# site serves the file $2
# shellcheck disable=SC2329  # the stand-ins are called by the block
installs() {
  local root
  root="$(mktemp -d "$T/root.XXXXXX")"
  mkdir -p "$root/etc/pki/rpm-gpg" "$root/etc/apt/keyrings"
  (
    cd "$root"
    served="$2"
    sudo() { "$@"; }
    apt() { :; }
    curl() { while [ $# -gt 1 ] && [ "$1" != -fsSLo ]; do shift; done; cp "$served" "$2"; }
    wget() { cp "$served" "$2"; }
    eval "$(sed -e "s|/etc/|$root/etc/|g" -e "s/@FINGERPRINT@\|\<[0-9A-F]\{40\}\>/$(fingerprint_of "$T/keys/repository")/g" "$1")"
  ) > /dev/null 2>&1 || true
  [ -n "$(find "$root/etc" -type f)" ]
}

# whether each fingerprint written in the files is that of the key committed here, or none is written yet
written_right() {
  local written ours=""
  written="$(grep -ohE '\<[0-9A-F]{40}\>' "$@" | sort -u || true)"
  [ -n "$written" ] || return 0
  if [ -e "$subject/tuatara-repositories.asc" ]; then
    ours="$(gpg --homedir "$T/none" --batch --with-colons --show-keys "$subject/tuatara-repositories.asc" |
      awk -F: '$1 == "fpr" { print $10; exit }')"
  fi
  [ "$written" = "$ours" ]
}

not_installs() {
  ! installs "$1" "$2"
}

removal_holds() {
  awk '/apt remove tuatara/ { r = 1 } r && /^sudo apt update/ { u = 1 } END { exit !u }' "$1"
}

test_docs() {
  local file dir block count remove wrong
  cat "$T/keys/repository.asc" "$T/keys/other.asc" > "$T/two-blocks"
  dir="$(mktemp -d "$T/both.XXXXXX")"
  GNUPGHOME="$dir" gpg -q --batch --import "$T/two-blocks"
  GNUPGHOME="$dir" gpg -q --batch --armor --export > "$T/two-keys"
  cat "$T/keys/repository.asc" "$T/keys/other.secret" > "$T/with-secret"
  : > "$T/empty"
  mkdir -m 700 "$T/none"
  for file in "$@"; do
    dir="$(mktemp -d "$T/blocks.XXXXXX")"
    passes "$file has the section" blocks "$file" "$dir"
    passes "$file: the fingerprint written is the repository's key's" written_right "$dir"/*
    count=0
    for block in "$dir"/*; do
      grep -qs -- '--show-keys --with-colons' "$block" || continue
      count=$((count + 1))
      passes "$file: the right key is put in place" installs "$block" "$T/keys/repository.asc"
      for wrong in keys/other.asc two-keys two-blocks with-secret empty; do
        passes "$file: not put in place, ${wrong##*/}" not_installs "$block" "$T/$wrong"
      done
    done
    passes "$file: Fedora's and Ubuntu's lines compare the fingerprint" test "$count" = 2
    remove="$(grep -ls 'dnf remove tuatara' "$dir"/* | head -n 1 || true)"
    passes "$file: removing on Fedora takes the repository's key cache" \
      grep -qsF 'sudo rm -rf /var/cache/libdnf5/tuatara-*' "${remove:-/dev/null}"
    passes "$file: removing on Ubuntu ends by reading the lists again" removal_holds "${remove:-/dev/null}"
    passes "$file: removing on Arch takes the packages kept, signed with the key that goes" \
      grep -qsF '/var/cache/pacman/pkg/tuatara-*' "${remove:-/dev/null}"
  done
}

# ---- the whole of make, in containers -------------------------------------

# shellcheck disable=SC2016  # the programs in quotes are run in the containers
test_make() {
  local tools=localhost/tuatara-repositories-tools fedora work="$T/make" repo="$T/make/repo"
  fedora="$(sed -n 's/^image=//p' "$subject/update.sh")"
  mkdir -p "$work/packages" "$repo"
  cp "$subject/update.sh" "$repo/"
  passes "the tools" "$repo/update.sh" tools
  # a key made in a container, and the packages: nothing of the machine's keyring
  passes "a key and small packages" podman run --rm --network=none --security-opt label=disable \
    -v "$work:/work" "$tools" bash -ec '
    export GNUPGHOME=$(mktemp -d)
    gpg -q --batch --pinentry-mode loopback --passphrase "" --quick-generate-key test ed25519 cert never
    fpr=$(gpg --with-colons -K | awk -F: "\$1 == \"fpr\" { print \$10; exit }")
    gpg -q --batch --pinentry-mode loopback --passphrase "" --quick-add-key $fpr ed25519 sign 2y
    gpg --armor --export > /work/repo/tuatara-repositories.asc
    gpg --armor --export-secret-subkeys > /work/secret
    gpg --armor --export-secret-keys > /work/primary
    echo 0.0.1 > /work/packages/version
    mkdir -p /tmp/deb/DEBIAN /tmp/pkg
    for arch in amd64 arm64; do
      printf "Package: tuatara\nVersion: 0.0.1\nArchitecture: %s\nMaintainer: T <t@example.org>\nDescription: t\n" \
        $arch > /tmp/deb/DEBIAN/control
      dpkg-deb --root-owner-group --build /tmp/deb /work/packages/tuatara_0.0.1_$arch.deb >/dev/null
    done
    printf "pkgname = tuatara\npkgbase = tuatara\npkgver = 0.0.1-1\npkgdesc = t\narch = x86_64\nsize = 0\n" \
      > /tmp/pkg/.PKGINFO
    bsdtar -C /tmp/pkg --zstd -cf /work/packages/tuatara-0.0.1-1-x86_64.pkg.tar.zst .PKGINFO'
  passes "small Fedora packages" podman run --rm --security-opt label=disable -v "$work:/work" "$fedora" bash -ec '
    dnf -y -q install rpm-build >/dev/null 2>&1
    printf "Name: tuatara\nVersion: 0.0.1\nRelease: 1\nSummary: t\nLicense: GPL\n%%description\nt\n%%files\n" \
      > /tmp/t.spec
    for arch in x86_64 aarch64; do
      rpmbuild -bb --quiet --target $arch --define "_topdir /tmp/rpm" /tmp/t.spec
    done
    cp /tmp/rpm/RPMS/*/*.rpm /work/packages/'
  passes "made and signed" env SIGNING_KEY="$(cat "$work/secret")" "$repo/update.sh" make "$work"
  # judged apart from the script, by a system that has the public key alone
  passes "every signature verifies and the lists name the packages" podman run --rm --network=none \
    --security-opt label=disable -v "$work:/work:ro" "$tools" bash -ec '
    export GNUPGHOME=$(mktemp -d)
    gpg -q --batch --import /work/repo/tuatara-repositories.asc
    cd /work/site
    gpg --verify rpm/repodata/repomd.xml.asc rpm/repodata/repomd.xml
    gpg --verify deb/InRelease
    for file in arch/x86_64/{tuatara.db,tuatara.files,*.zst}; do gpg --verify $file.sig $file; done
    rpmkeys --dbpath /tmp/db --import /work/repo/tuatara-repositories.asc
    for file in rpm/*.rpm; do rpmkeys --dbpath /tmp/db -Kv $file | grep -i "signature.*: OK"; done
    [ "$(grep -c "^Package: tuatara" deb/Packages)" = 2 ]
    gpg --decrypt deb/InRelease 2>/dev/null | grep "$(sha256sum < deb/Packages | cut -d" " -f1)"
    bsdtar -tf arch/x86_64/tuatara.db | grep tuatara-0.0.1'
  refused "the primary key given to make" "holds the primary key" \
    env SIGNING_KEY="$(cat "$work/primary")" "$repo/update.sh" make "$work"
}

# ---------------------------------------------------------------------------

mode="${1:-}"
[ $# = 0 ] || shift
case "$mode" in
  "")
    stand_ins
    for name in repository signer other revoked; do key "$name"; done
    # a copy that can still sign, for a tag signed before the revocation was published
    cp -r "$T/keys/revoked" "$T/keys/revoked_before"
    revocation="$T/keys/revoked/openpgp-revocs.d/$(fingerprint_of "$T/keys/revoked").rev"
    sed 's/^:---/---/' "$revocation" | GNUPGHOME="$T/keys/revoked" gpg -q --batch --import
    GNUPGHOME="$T/keys/revoked" gpg -q --batch --armor --export > "$T/keys/revoked.asc"
    key expired 1d '20200101T000000!'
    test_tag
    test_files
    test_order
    test_load_key
    test_site
    test_key_check
    test_new_key
    test_pages
    ;;
  make) test_make ;;
  docs)
    for name in repository other; do key "$name"; done
    test_docs "$@"
    ;;
  *) echo "Usage: ./test.sh [make | docs FILE...]" >&2; exit 2 ;;
esac
echo "Passed: $passed, failed: $failed"
[ "$failed" = 0 ]
