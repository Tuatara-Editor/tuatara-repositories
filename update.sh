#!/usr/bin/env bash
# update.sh --- Make the dnf, apt and pacman repositories of a published Tuatara release.
# Copyright (C) 2026 Michael A Jones.  GPL-3.0-or-later; see LICENSE.
# The packages are those of the release, taken only when each matches the
# release's SHA256SUMS and GitHub's build record says that Tuatara's release
# workflow built it from that version's tag (gh attestation verify, gh 2.68
# or later). The repositories made of them are the whole of the site that
# serves them: rpm/ for dnf (both processors), deb/ for apt (both), arch/
# for pacman (x86_64), the public key and the version. The lists and the Fedora
# and Arch packages are signed with the key whose public half is
# tuatara-repositories.asc beside this script, in a container cut off from the
# network. Needs curl, python3, gh and podman.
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

here="$(cd "$(dirname "$0")" && pwd)"
key_file="$here/tuatara-repositories.asc"
project=Tuatara-Editor/tuatara
site_url="${SITE_URL:-https://tuatara-editor.github.io/tuatara-repositories}"
# Fedora 44, which has the tools of all three: createrepo_c, rpmsign, apt-ftparchive, repo-add and gpg
image=registry.fedoraproject.org/fedora:44@sha256:12151022b0ec7cb4d70ae14e4a4d319377323265d7198b69dd53ec92713198d5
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
  local version="" force="" dir published sums url name hash pattern found
  while [ $# -gt 1 ]; do
    case "$1" in
      --release) version="$2"; shift 2 ;;
      --force) force=t; shift ;;
      *) die "fetch takes --release VERSION, --force and a directory" ;;
    esac
  done
  dir="${1:?fetch needs a directory}"
  [ -f "$key_file" ] || die "$key_file is missing: see README.md, The signing key"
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
      --signer-workflow "$project/.github/workflows/release.yml" --source-ref "refs/tags/$version" \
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
}

check_signature() {
  gpg -q --batch --verify "$@" 2>/tmp/log ||
    { cat /tmp/log >&2; die "${1##*/} does not verify with tuatara-repositories.asc"; }
}

# run in the tools image: the signing key on standard input, the packages in /packages, the site made in /site
inside() {
  local version fingerprint file
  version="$(cat /packages/version)"
  export GNUPGHOME=/keys/sign
  # rpmsign looks for a terminal to ask a passphrase on; the key has none
  export GPG_TTY=/dev/null
  mkdir -m 700 "$GNUPGHOME" /keys/check
  gpg -q --batch --import "$key_file"
  gpg -q --batch --import || die "SIGNING_KEY is no key"
  fingerprint="$(gpg --batch --with-colons --show-keys "$key_file" | awk -F: '$1 == "fpr" { print $10; exit }')"
  [ "$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "sec" { n++ } $1 == "fpr" && n && !f { f = $10 }
                                                           END { print n, f }')" = "1 $fingerprint" ] ||
    die "SIGNING_KEY is not the key of tuatara-repositories.asc"
  [ "$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "sec" { print $15 }')" = "#" ] ||
    die "SIGNING_KEY holds the primary key: give the signing subkey alone"
  echo | gpg --batch --pinentry-mode error --local-user "$fingerprint" --sign >/dev/null 2>&1 ||
    die "SIGNING_KEY has no subkey that signs without a passphrase and is in tuatara-repositories.asc"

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

  # every signature checked as a system that has the public key alone checks it
  export GNUPGHOME=/keys/check
  gpg -q --batch --import "$key_file"
  check_signature /site/rpm/repodata/repomd.xml.asc /site/rpm/repodata/repomd.xml
  check_signature /site/deb/InRelease
  for file in /site/arch/x86_64/{tuatara.db,*.pkg.tar.zst}; do check_signature "$file.sig" "$file"; done
  rpmkeys --dbpath /tmp/rpmdb --import "$key_file"
  for file in /site/rpm/*.rpm; do
    rpmkeys --dbpath /tmp/rpmdb -Kv "$file" | grep -qi 'signature.*: OK' ||
      die "${file##*/}: its signature does not verify with tuatara-repositories.asc"
  done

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
