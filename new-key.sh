#!/usr/bin/env bash
# new-key.sh --- Make, renew and export the key that signs Tuatara's package repositories.
# Copyright (C) 2026 Michael A Jones.  GPL-3.0-or-later; see LICENSE.
# The key is a primary key that only certifies, kept offline, and a signing
# subkey with an end date, which alone goes to GitHub. Both are Ed25519. DIR is
# a GnuPG home of its own, on the offline medium: never your own keyring.
# Usage: new-key.sh new DIR     make the key, and put it in DIR, which must not be there yet
#        new-key.sh renew DIR   put the signing subkey's end two years from today
#        new-key.sh export DIR  write the secret for GitHub again
# new and renew write tuatara-repositories.asc beside this script (the public
# key, to be committed). new and export write the signing subkey, without a
# passphrase, to a file in memory and say where: the secret SIGNING_KEY of the
# GitHub repository. new makes the key in memory and copies it to DIR only once
# every part of it has a passphrase; otherwise nothing is left in DIR.
# PINENTRY, when set, names the program that asks for passphrases.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
name="Tuatara package repositories <tuatara-editor@users.noreply.github.com>"
ends=2y

die() {
  echo "new-key.sh: $*" >&2
  exit 1
}

usage() {
  echo "Usage: new-key.sh new|renew|export DIR" >&2
  exit 2
}
[ $# = 2 ] || usage
command="$1" dir="$2"
case "$command" in new|renew|export) ;; *) usage ;; esac

if [ "$command" = new ]; then
  [ ! -e "$dir" ] && [ ! -L "$dir" ] || die "$dir is there already"
else
  [ -d "$dir" ] || die "$dir is not there"
  dir="$(cd "$dir" && pwd)"
  for own in "$HOME/.gnupg" "${GNUPGHOME:-}"; do
    [ -z "$own" ] || [ ! "$dir" -ef "$own" ] || die "not in your own keyring"
  done
fi

# keyrings of the moment are kept in memory, never on a disk
memory="${XDG_RUNTIME_DIR:-/dev/shm}"
[ -d "$memory" ] && [ -w "$memory" ] || die "$memory, where the key is worked on in memory, cannot be written"
case "$(stat -f -c %T "$memory")" in
  tmpfs|ramfs) ;;
  *) die "$memory is not in memory: set XDG_RUNTIME_DIR to a directory that is" ;;
esac
scratch="$(mktemp -d "$memory/tuatara-key.XXXXXX")"
# DIR while it is being filled, taken away again unless the script gets to the end of that
filling=""
cleanup() {
  local home
  for home in "$scratch"/{k,a,b} "$dir"; do
    [ ! -d "$home" ] || GNUPGHOME="$home" gpgconf --kill gpg-agent
  done
  [ -z "$filling" ] || rm -rf "$filling"
  rm -rf "$scratch"
}
trap cleanup EXIT

# have the keyring $1 ask for passphrases by PINENTRY, when that is set
window_of() {
  [ -z "${PINENTRY:-}" ] && return
  GNUPGHOME="$1" gpgconf --kill gpg-agent
  gpg-agent --homedir "$1" --pinentry-program "$PINENTRY" --daemon > /dev/null 2>&1
}

# a new keyring $1 in the scratch directory
keyring() {
  mkdir -m 700 "$1"
  window_of "$1"
}

fingerprint() {
  gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }'
}

# whether every secret key of the keyring $1, the primary and each subkey, is under a passphrase
protected_p() {
  local file count=0
  for file in "$1"/private-keys-v1.d/*.key; do
    [ -f "$file" ] && grep -aq 'protected-private-key' "$file" && ! grep -aq '(private-key' "$file" || return 1
    count=$((count + 1))
  done
  [ "$count" -ge 2 ]
}

# whether the subkey in the export $1 signs with no passphrase, tried in the new keyring $2
signs_unattended_p() {
  keyring "$2"
  GNUPGHOME="$2" gpg -q --batch --import "$1" 2>/dev/null &&
    echo | GNUPGHOME="$2" gpg --batch --pinentry-mode error --local-user "$key" --sign >/dev/null 2>&1
}

# the signing subkey alone, without a passphrase, into $scratch/subkey.asc
export_subkey() {
  (umask 077 && gpg --armor --output "$scratch/subkey.asc" --export-secret-subkeys "$key")
  if ! signs_unattended_p "$scratch/subkey.asc" "$scratch/a"; then
    echo "The subkey has a passphrase, which GitHub cannot type. Asked for it, give the offline key's;"
    echo "asked for a new one, leave it empty. That it lacks the primary key's secret is as meant."
    # gpg fails on the primary key, whose secret this keyring does not hold
    GNUPGHOME="$scratch/a" gpg --passwd "$key" || true
    (umask 077 && GNUPGHOME="$scratch/a" gpg --yes --armor --output "$scratch/subkey.asc" \
       --export-secret-subkeys "$key")
    signs_unattended_p "$scratch/subkey.asc" "$scratch/b" ||
      die "the subkey still has a passphrase: nothing was exported"
  fi
}

# the public key of the keyring in use, to be committed
export_public() {
  gpg --batch --yes --armor --export-options export-minimal --output "$here/tuatara-repositories.asc" --export "$key"
}

# the exported subkey where the person can give it to GitHub: a file in memory, gone at the next start
hand_over() {
  local out
  out="$(mktemp -d "$memory/tuatara-subkey.XXXXXX")"
  (umask 077 && cp "$scratch/subkey.asc" "$out/signing-subkey.asc")
  echo "Signing subkey, in memory: $out/signing-subkey.asc"
  echo "Give it to GitHub, then: rm -r $out"
}

case "$command" in
  new)
    export GNUPGHOME="$scratch/k"
    keyring "$GNUPGHOME"
    # made without a passphrase, so that the subkey exported for GitHub has none; the offline key gets one below
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-generate-key "$name" ed25519 cert never
    key="$(fingerprint)"
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-add-key "$key" ed25519 sign "$ends"
    export_subkey
    echo "Now a passphrase for the offline key:"
    # gpg's exit status does not tell of a window closed or a passphrase left empty
    gpg --passwd "$key" || true
    gpgconf --kill gpg-agent
    protected_p "$GNUPGHOME" || die "the offline key got no passphrase: nothing was made"
    find "$GNUPGHOME" -type s -delete
    mkdir -m 700 "$dir" || die "$dir cannot be made"
    filling="$dir"
    cp -R "$GNUPGHOME/." "$dir/"
    protected_p "$dir" || die "$dir does not hold the key as it was made: nothing was left there"
    export_public
    filling=""
    hand_over
    ;;
  renew)
    export GNUPGHOME="$dir"
    window_of "$dir"
    key="$(fingerprint)"
    # each subkey by name, one that has ended too, which "*" would pass over
    mapfile -t subkeys < <(gpg --batch --with-colons --list-options show-unusable-subkeys --list-keys "$key" |
                             awk -F: '$1 == "sub" { use = $2 != "r" } $1 == "fpr" && use { print $10; use = 0 }')
    [ ${#subkeys[@]} -gt 0 ] || die "$dir has no subkey to renew"
    gpg --quick-set-expire "$key" "$ends" "${subkeys[@]}" || die "the end date was not changed"
    # the new end is read back: gpg can change nothing and still report success
    after=$(($(date +%s) + 729 * 86400))
    [ "$(gpg --batch --with-colons --list-options show-unusable-subkeys --list-keys "$key" |
           awk -F: -v after="$after" '$1 == "sub" && $2 != "r" { if ($7 >= after) late++; else early++ }
                                      END { print late + 0, early + 0 }')" = "${#subkeys[@]} 0" ] ||
      die "the subkey does not end two years from today: nothing was published"
    export_public
    ;;
  export)
    export GNUPGHOME="$dir"
    window_of "$dir"
    key="$(fingerprint)"
    export_subkey
    hand_over
    ;;
esac

echo "Fingerprint: $key"
[ "$command" = export ] || echo "Public key: $here/tuatara-repositories.asc"
