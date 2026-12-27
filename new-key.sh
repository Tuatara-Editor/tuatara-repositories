#!/usr/bin/env bash
# new-key.sh --- Make, renew and export the key that signs Tuatara's package repositories.
# Copyright (C) 2026 Michael A Jones.  GPL-3.0-or-later; see LICENSE.
# The key is a primary key that only certifies, kept offline, and a signing
# subkey with an end date, which alone goes to GitHub. Both are Ed25519. DIR is
# a GnuPG home of its own, on the offline medium: never your own keyring.
# Usage: new-key.sh new DIR     make the key in DIR, which must not be there yet
#        new-key.sh renew DIR   put the signing subkey's end two years from today
#        new-key.sh export DIR  write the two files below again, after changes by hand
# Each writes tuatara-repositories.asc beside this script (the public key, to be
# committed) and DIR/signing-subkey.asc (the secret SIGNING_KEY of the GitHub
# repository; delete it once it is there).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
name="Tuatara package repositories <tuatara-editor@users.noreply.github.com>"
ends=2y

usage() {
  echo "Usage: new-key.sh new|renew|export DIR" >&2
  exit 2
}
[ $# = 2 ] || usage
command="$1"
case "$command" in new|renew|export) ;; *) usage ;; esac

if [ "$command" = new ]; then
  [ ! -e "$2" ] || { echo "new-key.sh: $2 is there already" >&2; exit 1; }
  mkdir -m 700 "$2"
fi
dir="$(cd "$2" && pwd)"
[ "$dir" != "$HOME/.gnupg" ] || { echo "new-key.sh: not in your own keyring" >&2; exit 1; }
export GNUPGHOME="$dir"
# keyrings of the moment, in memory on most systems, to take the passphrase off what goes to GitHub
scratch="$(mktemp -d)"
cleanup() {
  local home
  for home in "$dir" "$scratch/a" "$scratch/b"; do
    [ ! -d "$home" ] || GNUPGHOME="$home" gpgconf --kill gpg-agent
  done
  rm -rf "$scratch"
}
trap cleanup EXIT

fingerprint() {
  gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }'
}

# whether the subkey in the export $1 signs with no passphrase, tried in the new keyring $2
signs_unattended_p() {
  mkdir -m 700 "$2"
  GNUPGHOME="$2" gpg -q --batch --import "$1" 2>/dev/null &&
    echo | GNUPGHOME="$2" gpg --batch --pinentry-mode error --local-user "$key" --sign >/dev/null 2>&1
}

# the signing subkey alone, without a passphrase, into DIR/signing-subkey.asc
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
      { echo "new-key.sh: the subkey still has a passphrase: nothing was exported" >&2; exit 1; }
  fi
  (umask 077 && cp "$scratch/subkey.asc" "$dir/signing-subkey.asc")
}

case "$command" in
  new)
    # made without a passphrase, so that the subkey exported for GitHub has none; the offline key gets one below
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-generate-key "$name" ed25519 cert never
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-add-key "$(fingerprint)" ed25519 sign "$ends"
    ;;
  renew)
    gpg --quick-set-expire "$(fingerprint)" "$ends" '*'
    ;;
esac

key="$(fingerprint)"
gpg --batch --yes --armor --export-options export-minimal --output "$here/tuatara-repositories.asc" --export "$key"
# renewing needs no new secret: the end date travels in the public key
if [ "$command" != renew ]; then
  export_subkey
fi
if [ "$command" = new ]; then
  echo "Now a passphrase for the offline key:"
  gpg --passwd "$key"
fi

echo "Fingerprint: $key"
echo "Public key: $here/tuatara-repositories.asc"
[ "$command" = renew ] || echo "Signing subkey: $dir/signing-subkey.asc"
