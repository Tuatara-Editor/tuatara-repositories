#!/usr/bin/env bash
# update.sh --- Make the dnf, apt and pacman repositories of a published Tuatara release.
# Copyright (C) 2026 Michael A Jones.  GPL-3.0-or-later; see LICENSE.
# The packages are those of the release, taken only when the version's tag is
# signed with the key in tuatara-release-signer.asc, each package matches the
# release's SHA256SUMS, and GitHub's build record says that Tuatara's release
# workflow built it from the commit that tag signs (gh attestation verify, gh
# 2.68 or later). The repositories made of them are the whole of the site that
# serves them: rpm/ for dnf (both processors), deb/ for apt (both), arch/
# for pacman (x86_64), the public key and the version. The lists and the Fedora
# and Arch packages are signed with the key whose public half is
# tuatara-repositories.asc beside this script, in a container cut off from the
# network. Needs curl, python3, gpg, gh and podman.
# Usage: update.sh [--release VERSION] [--force] DIR           all of the below, into DIR/site
#        update.sh fetch [--release VERSION] [--force] DIR     the packages into DIR/packages
#        update.sh tools                                       the image the repositories are made in
#        update.sh make DIR                                    DIR/site from DIR/packages, signed
#        update.sh key-check                                   fail when the signing key ends soon
# fetch takes the newest release published (a pre-release counts while it is
# a 0.x one), or VERSION. When the site holds that version and this key
# already it takes nothing and makes the file DIR/nothing-new. It stops when
# the site holds a newer version: --force replaces it all the same, as when a
# release has been withdrawn.
# make reads the secret signing subkey, armored and without a passphrase, from
# the environment variable SIGNING_KEY.
# SITE_URL is where the site is served, for trying this on your own machine.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
key_file="$here/tuatara-repositories.asc"
# the key Tuatara's version tags are signed with, and its fingerprint as the manual's chapter 19 gives it
signer_file="$here/tuatara-release-signer.asc"
signer_fingerprint=9938B239826B86238AF8FCD8174D492DDF3F6B9D
project=Tuatara-Editor/tuatara
site_url="${SITE_URL:-https://tuatara-editor.github.io/tuatara-repositories}"
# Fedora 44, which has the tools of all three: createrepo_c, rpmsign, apt-ftparchive, repo-add and gpg
image=registry.fedoraproject.org/fedora:44@sha256:edabade172976c6dae229b300a1f88edea804bc94e9836edb7304059eb3aa2a5
tools_image=localhost/tuatara-repositories-tools
# days before the signing subkey's end at which key-check starts to fail
warn_days=90

die() {
  echo "update.sh: $*" >&2
  exit 1
}

https_curl() {
  curl -sSfL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 30 --max-time 1200 "$@"
}

# the answer of GitHub's API for the path $1, the token (when set) given on curl's input, out of the process list
github_api() {
  { [ -z "${GITHUB_TOKEN:-}" ] || printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN"; } |
    https_curl --config - -H 'Accept: application/vnd.github+json' "https://api.github.com/$1"
}

version_p() {
  [[ "$1" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]
}

newest_release() {
  local releases
  releases="$(github_api "repos/$project/releases?per_page=30")" || die "GitHub did not list the releases"
  python3 -I -c '
import json, re, sys
found = []
for release in json.load(sys.stdin):
    tag = release["tag_name"]
    if release["draft"] or not re.fullmatch(r"[0-9]+(\.[0-9]+){1,2}", tag):
        continue
    numbers = [int(n) for n in tag.split(".")]
    if release["prerelease"] and numbers[0] > 0:
        continue
    found.append((numbers, tag))
if not found:
    sys.exit("update.sh: no release is published")
print(max(found)[1])' <<<"$releases"
}

# the commit that the tag of version $1 names, printed once the tag's signature is found good; $2 a directory to work in
tag_commit() {
  local version="$1" work="$2/tag" object status header
  rm -rf "$work"
  mkdir -p "$work"
  mkdir -m 700 "$work/gpg"
  github_api "repos/$project/git/ref/tags/$version" > "$work/ref.json" || die "GitHub has no tag $version"
  object="$(python3 -I -c '
import json, re, sys
reference = json.load(open(sys.argv[1]))
tag = reference["object"]
if reference["ref"] == "refs/tags/" + sys.argv[2] and tag["type"] == "tag" and re.fullmatch("[0-9a-f]{40}", tag["sha"]):
    print(tag["sha"])' "$work/ref.json" "$version")" || die "the tag $version cannot be read"
  [ -n "$object" ] || die "the tag $version is not a signed tag"
  github_api "repos/$project/git/tags/$object" > "$work/tag.json" || die "GitHub did not give the tag $version"
  python3 -I -c '
import json, sys
verification = json.load(open(sys.argv[1]))["verification"]
for name in "payload", "signature":
    open(sys.argv[2] + "/" + name, "wb").write((verification[name] or "").encode())' "$work/tag.json" "$work" ||
    die "the tag $version cannot be read"
  GNUPGHOME="$work/gpg" gpg -q --batch --import "$signer_file" 2>/dev/null || die "$signer_file holds no key"
  [ "$(GNUPGHOME="$work/gpg" gpg --batch --with-colons --list-keys |
         awk -F: '$1 == "pub" { p = 1; next } $1 == "fpr" && p { print $10; p = 0 }')" = "$signer_fingerprint" ] ||
    die "$signer_file does not hold the key $signer_fingerprint alone"
  # that keyring holds the signer alone; GOODSIG is not said of an expired or revoked key or signature
  status="$(GNUPGHOME="$work/gpg" gpg --batch --status-fd 1 --verify "$work/signature" "$work/payload" 2>/dev/null)" ||
    die "the tag $version is not signed with the key of tuatara-release-signer.asc"
  grep -q '^\[GNUPG:\] GOODSIG ' <<<"$status" || die "the key that signed the tag $version has expired or is revoked"
  # what was signed names the version itself, so that an older version's tag does not pass under a newer name
  header="$(sed '/^$/q' "$work/payload")"
  [ "$(sed -n 's/^tag //p' <<<"$header")" = "$version" ] || die "the signed tag under $version names another version"
  [ "$(sed -n 's/^type //p' <<<"$header")" = commit ] || die "the tag $version does not name a commit"
  object="$(sed -n 's/^object //p' <<<"$header")"
  [[ "$object" =~ ^[0-9a-f]{40}$ ]] || die "the tag $version does not name a commit"
  rm -rf "$work"
  echo "$object"
}

# the file $1 of the site into $2; returns 1 when the site has none, and stops when it cannot be asked
published_file() {
  local protocols='=https' status
  case "$site_url" in http://localhost[:/]*|http://127.0.0.1[:/]*) protocols='=http' ;; esac
  status="$(curl -sS --proto "$protocols" --retry 3 --max-time 60 -o "$2" -w '%{http_code}' "$site_url/$1")" ||
    die "$site_url does not answer: what it holds is not known"
  case "$status" in
    200) return 0 ;;
    404) return 1 ;;
    *) die "$site_url/$1 answered $status: what the site holds is not known" ;;
  esac
}

fetch() {
  local version="" force="" dir published sums url name hash pattern found commit
  while [ $# -gt 1 ]; do
    case "$1" in
      --release) version="$2"; shift 2 ;;
      --force) force=t; shift ;;
      *) die "fetch takes --release VERSION, --force and a directory" ;;
    esac
  done
  dir="${1:?fetch needs a directory}"
  [ -f "$key_file" ] || die "$key_file is missing: see README.md, The signing key"
  [ -f "$signer_file" ] || die "$signer_file is missing"
  [ -n "$version" ] || version="$(newest_release)"
  version_p "$version" || die "$version is no version of Tuatara"
  mkdir -p "$dir"
  rm -rf "$dir/packages" "$dir/nothing-new"

  published=""
  if published_file version "$dir/published"; then
    published="$(head -c 40 "$dir/published")"
    version_p "$published" || die "$site_url/version does not hold a version"
  fi
  if [ -z "$force" ] && [ -n "$published" ]; then
    if [ "$published" = "$version" ]; then
      if published_file tuatara-repositories.asc "$dir/published-key" && cmp -s "$dir/published-key" "$key_file"; then
        echo "Tuatara $version is published already"
        : > "$dir/nothing-new"
        return 0
      fi
    elif [ "$(printf '%s\n' "$version" "$published" | sort -V | tail -n 1)" = "$published" ]; then
      die "the site holds $published, newer than $version; --force replaces it"
    fi
  fi

  commit="$(tag_commit "$version" "$dir")"
  url="https://github.com/$project/releases/download/$version"
  mkdir "$dir/packages"
  https_curl -o "$dir/packages/SHA256SUMS" "$url/SHA256SUMS" || die "Tuatara $version has no SHA256SUMS"
  https_curl -o "$dir/record.json" "$url/tuatara-$version.attestation.json" ||
    die "Tuatara $version has no build record"
  sums="$dir/packages/SHA256SUMS"
  local v="${version//./\\.}"
  for pattern in "tuatara-$v-[A-Za-z0-9.]+\.x86_64\.rpm" "tuatara-$v-[A-Za-z0-9.]+\.aarch64\.rpm" \
                 "tuatara_$v\.[A-Za-z0-9.]+_amd64\.deb" "tuatara_$v\.[A-Za-z0-9.]+_arm64\.deb" \
                 "tuatara-$v\.[A-Za-z0-9.]+-1-x86_64\.pkg\.tar\.zst"; do
    found="$(sed -nE "s/^([0-9a-f]{64}) [ *]($pattern)$/\1 \2/p" "$sums")"
    [ "$(grep -c . <<<"$found")" = 1 ] || die "Tuatara $version does not have one package matching $pattern"
    read -r hash name <<<"$found"
    https_curl -o "$dir/packages/$name" "$url/$name" || die "$name could not be downloaded"
    echo "$hash  $dir/packages/$name" | sha256sum -c --status || die "$name does not match SHA256SUMS"
    gh attestation verify "$dir/packages/$name" --repo "$project" --bundle "$dir/record.json" \
      --cert-identity "https://github.com/$project/.github/workflows/release.yml@refs/tags/$version" \
      --source-ref "refs/tags/$version" --source-digest "$commit" \
      --deny-self-hosted-runners >/dev/null || die "$name: GitHub's build record does not vouch for it"
    echo "$name: as GitHub built it"
  done
  rm "$dir/packages/SHA256SUMS"
  echo "$version" > "$dir/packages/version"
}

tools() {
  local container="tuatara-repositories-setup-$$"
  # shellcheck disable=SC2064  # the name is known now
  trap "podman rm -f -t 0 $container >/dev/null 2>&1 || true" EXIT
  local log
  log="$(podman run --name "$container" "$image" \
           dnf -y -q install createrepo_c rpm-sign apt apt-utils pacman gnupg2 2>&1)" ||
    die "the tools could not be installed: $log"
  podman commit -q "$container" "$tools_image" >/dev/null
  podman rm "$container" >/dev/null
  trap - EXIT
}

# whether the signed rpm $2 is the rpm $1 with another signature header: the same lead before it and the same
# octets after it, and the header itself small and without a key
same_rpm() {
  python3 -I -c '
import sys

def parts(path):
    data = open(path, "rb").read()
    if data[96:100] != b"\x8e\xad\xe8\x01":
        sys.exit(1)
    end = 112 + 16 * int.from_bytes(data[104:108], "big") + int.from_bytes(data[108:112], "big")
    end += -end % 8
    if end >= len(data):
        sys.exit(1)
    return data[:96], data[96:end], data[end:]

fetched, signed = parts(sys.argv[1]), parts(sys.argv[2])
sys.exit(0 if fetched[0] == signed[0] and fetched[2] == signed[2] and len(signed[1]) < 1 << 16
         and b"PRIVATE KEY" not in signed[1] else 1)' "$1" "$2"
}

# stops unless the site of DIR/site holds what is made of DIR/packages and not a file more, checked from outside
# the container that made it, whose tools are Fedora's newest
check_site() {
  local dir="$1" site="$1/site" expected found file name
  [ -z "$(find "$site" ! -type f ! -type d)" ] || die "the site holds something that is no file"
  expected="$(
    printf '%s\n' tuatara-repositories.asc version deb/InRelease deb/Packages deb/Packages.gz \
      rpm/repodata/{repomd.xml,repomd.xml.asc,primary.xml.zst,filelists.xml.zst,other.xml.zst} \
      arch/x86_64/tuatara.{db,files}{,.sig}
    for file in "$dir"/packages/*.rpm; do echo "rpm/${file##*/}"; done
    for file in "$dir"/packages/*.deb; do echo "deb/${file##*/}"; done
    for file in "$dir"/packages/*.pkg.tar.zst; do printf 'arch/x86_64/%s\n' "${file##*/}" "${file##*/}.sig"; done
  )"
  found="$(cd "$site" && find . -type f | sed -E 's|^\./||; s|^(rpm/repodata/)[0-9a-f]{64}-|\1|')"
  [ "$(LC_ALL=C sort <<<"$found")" = "$(LC_ALL=C sort <<<"$expected")" ] ||
    die "the site does not hold the files expected: $(diff <(LC_ALL=C sort <<<"$expected") \
      <(LC_ALL=C sort <<<"$found") | grep '^[<>]' | tr '\n' ' ')"
  cmp -s "$key_file" "$site/tuatara-repositories.asc" || die "the site's public key is not this one"
  cmp -s "$dir/packages/version" "$site/version" || die "the site names another version"
  # the rpms are signed within; the others are the release's files as they are
  for file in "$dir"/packages/*.rpm; do
    same_rpm "$file" "$site/rpm/${file##*/}" || die "rpm/${file##*/} is not the file fetched, signed"
  done
  for file in "$dir"/packages/*.{deb,pkg.tar.zst}; do
    name="${file##*/}"
    case "$name" in *.deb) name="deb/$name" ;; *) name="arch/x86_64/$name" ;; esac
    cmp -s "$file" "$site/$name" || die "$name is not the file fetched"
  done
  ! grep -rqa --exclude='*.rpm' --exclude='*.deb' --exclude='*.zst' 'PRIVATE KEY' "$site" ||
    die "the site holds a private key"
}

make_site() {
  local dir
  dir="$(cd "${1:?make needs a directory}" && pwd)"
  [ -f "$dir/packages/version" ] || die "$dir/packages holds nothing fetched"
  [ -n "${SIGNING_KEY:-}" ] || die "SIGNING_KEY is not set"
  rm -rf "$dir/site"
  mkdir "$dir/site"
  # the key goes in on standard input and stays in the container's memory
  printf '%s\n' "$SIGNING_KEY" |
    podman run --rm -i --network=none --security-opt label=disable --tmpfs /keys:mode=700 \
      -v "$here/update.sh:/repo/update.sh:ro" -v "$key_file:/repo/tuatara-repositories.asc:ro" \
      -v "$dir/packages:/packages:ro" -v "$dir/site:/site" "$tools_image" bash /repo/update.sh inside
  check_site "$dir"
}

check_signature() {
  local said
  said="$(gpg -q --batch --verify "$@" 2>&1)" ||
    die "${1##*/} does not verify with tuatara-repositories.asc: $said"
}

# every signature of the site $1 checked as a system that has the public key alone checks it; GNUPGHOME and $2,
# a directory for rpm's keys, are new ones
check_signatures() {
  local site="$1" file said
  gpg -q --batch --import "$key_file"
  check_signature "$site/rpm/repodata/repomd.xml.asc" "$site/rpm/repodata/repomd.xml"
  check_signature "$site/deb/InRelease"
  for file in "$site"/arch/x86_64/{tuatara.db,tuatara.files,*.pkg.tar.zst}; do
    check_signature "$file.sig" "$file"
  done
  rpmkeys --dbpath "$2" --import "$key_file"
  for file in "$site"/rpm/*.rpm; do
    # read whole before it is searched: a grep that stops at the first match breaks the pipe rpmkeys still writes to
    { said="$(rpmkeys --dbpath "$2" -Kv "$file")" && grep -qi 'signature.*: OK' <<< "$said"; } ||
      die "${file##*/}: its signature does not verify with tuatara-repositories.asc"
  done
}

# the public key and the secret on standard input into the keyring of GNUPGHOME, and the fingerprint printed;
# stops unless the secret is the signing subkey of that public key, alone and without a passphrase
load_key() {
  local fingerprint listed
  gpg -q --batch --import "$key_file"
  gpg -q --batch --import || die "SIGNING_KEY is no key"
  fingerprint="$(gpg --batch --with-colons --show-keys "$key_file" | awk -F: '$1 == "fpr" { print $10; exit }')"
  listed="$(gpg --batch --with-colons --list-secret-keys)"
  [ "$(awk -F: '$1 == "sec" { n++ } $1 == "fpr" && n && !f { f = $10 } END { print n, f }' <<<"$listed")" = \
    "1 $fingerprint" ] || die "SIGNING_KEY is not the key of tuatara-repositories.asc"
  [ "$(awk -F: '$1 == "sec" { print $15 }' <<<"$listed")" = "#" ] ||
    die "SIGNING_KEY holds the primary key: give the signing subkey alone"
  echo | gpg --batch --pinentry-mode error --local-user "$fingerprint" --sign >/dev/null 2>&1 ||
    die "SIGNING_KEY has no subkey that signs without a passphrase and is in tuatara-repositories.asc"
  echo "$fingerprint"
}

# run in the tools image: the signing key on standard input, the packages in /packages, the site made in /site
inside() {
  local version fingerprint file
  version="$(cat /packages/version)"
  export GNUPGHOME=/keys/sign
  # rpmsign looks for a terminal to ask a passphrase on; the key has none
  export GPG_TTY=/dev/null
  mkdir -m 700 "$GNUPGHOME" /keys/check
  fingerprint="$(load_key)"

  mkdir -p /site/rpm /site/deb /site/arch/x86_64
  cp "$key_file" /site/tuatara-repositories.asc

  cp /packages/*.rpm /site/rpm/
  rpmsign --define "_gpg_name $fingerprint" --define "_openpgp_sign_id $fingerprint" \
    --addsign /site/rpm/*.rpm >/dev/null
  createrepo_c -q /site/rpm
  gpg --batch --armor --detach-sign /site/rpm/repodata/repomd.xml

  cp /packages/*.deb /site/deb/
  cd /site/deb
  apt-ftparchive packages . > Packages
  gzip -9nk Packages
  apt-ftparchive -o APT::FTPArchive::Release::Origin=Tuatara -o APT::FTPArchive::Release::Label=Tuatara \
    release . > /tmp/Release
  gpg --batch --clearsign -o InRelease /tmp/Release

  cp /packages/*.pkg.tar.zst /site/arch/x86_64/
  cd /site/arch/x86_64
  for file in *.pkg.tar.zst; do gpg --batch --detach-sign "$file"; done
  repo-add -q -s -k "$fingerprint" tuatara.db.tar.gz ./*.pkg.tar.zst >/dev/null
  # pacman asks for tuatara.db and tuatara.db.sig: files of their own, in place of repo-add's links
  for file in db files; do
    rm "tuatara.$file" "tuatara.$file.sig"
    mv "tuatara.$file.tar.gz" "tuatara.$file"
    mv "tuatara.$file.tar.gz.sig" "tuatara.$file.sig"
  done

  export GNUPGHOME=/keys/check
  check_signatures /site /tmp/rpmdb

  # GitHub Pages takes a site of 1 GB
  [ "$(du -sm /site | cut -f1)" -lt 900 ] || die "the site is too large for GitHub Pages"
  echo "$version" > /site/version
  echo "Tuatara $version: the repositories are made and signed"
}

key_check() {
  local ends now home
  [ -f "$key_file" ] || die "$key_file is missing"
  now="$(date +%s)"
  # the latest end among the subkeys that sign and are not revoked; a subkey without an end has an empty field
  home="$(mktemp -d)"
  ends="$(GNUPGHOME="$home" gpg --batch --with-colons --show-keys "$key_file" |
            awk -F: '$1 == "sub" && $2 != "r" && $12 ~ /s/ { print $7 == "" ? "never" : $7 }' | sort -V | tail -n 1)"
  rm -rf "$home"
  [ -n "$ends" ] || die "tuatara-repositories.asc has no signing subkey"
  [ "$ends" != never ] || die "the signing subkey has no end date"
  [ $((ends - now)) -gt $((warn_days * 86400)) ] ||
    die "the signing subkey ends on $(date -u -d "@$ends" +%F): renew it (README.md, The signing key)"
  echo "The signing subkey ends on $(date -u -d "@$ends" +%F)"
}

main() {
  case "${1:-}" in
    fetch) shift; fetch "$@" ;;
    tools) tools ;;
    make) shift; make_site "$@" ;;
    inside) inside ;;
    key-check) key_check ;;
    ""|-h|--help) sed -n '2,/^set -euo/{/^set/!s/^# \{0,1\}//p}' "$0"; exit 2 ;;
    *)
      dir="${!#}"
      fetch "$@"
      if [ ! -f "$dir/nothing-new" ]; then
        tools
        make_site "$dir"
      fi
      ;;
  esac
}

# sourced by the tests, which call the functions themselves
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
