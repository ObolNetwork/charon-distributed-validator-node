#!/usr/bin/env bash

set -e

# The vc-files service leaves Nimbus's keystores, per-validator proposer settings and flags in .charon/vc-files
# before this starts, in Nimbus's own layout: a directory per validator with its keystore and settings, the
# passwords apart.
CHARON_BUNDLE_DIR="/opt/charon/vc-files/bundle"
CHARON_CLAIMED_DIR="/opt/charon/vc-files/claimed"
CHARON_KEYS_DIR="${CHARON_CLAIMED_DIR}/keys"
CHARON_CONFIG_DIR="${CHARON_CLAIMED_DIR}/config"
VC_DATA_DIR="/home/user/data"
VC_KEYS_DIR="${VC_DATA_DIR}/validators"
VC_SECRETS_DIR="${VC_DATA_DIR}/secrets"

# Docker creates missing bind mount directories as root. Start as root only to
# hand the data directory to uid 1000, then re-run this script as uid 1000.
if [ "$(id -u)" = "0" ]; then
  chown -R 1000:1000 "${VC_DATA_DIR}"
  chmod 700 "${VC_DATA_DIR}"
  HOME="$(getent passwd 1000 | cut -d: -f6)" exec setpriv --reuid=1000 --regid=1000 --init-groups "$0" "$@"
fi

# Claim the bundle with one rename, so vc-files cannot replace it while it is imported. A new bundle replaces one
# claimed before, e.g. another client's. Without a new one, an import that was interrupted starts over from the
# bundle it claimed.
rm -rf "${CHARON_CLAIMED_DIR}.new"
if mv "${CHARON_BUNDLE_DIR}" "${CHARON_CLAIMED_DIR}.new" 2>/dev/null; then
    rm -rf "${CHARON_CLAIMED_DIR}"
    mv "${CHARON_CLAIMED_DIR}.new" "${CHARON_CLAIMED_DIR}"
fi

if [ -d "${CHARON_CLAIMED_DIR}" ]; then
    # vc-files writes the files for the client in VC, which can differ from the one the profiles start. Its layout
    # is not this client's, so stop before replacing any keys.
    FILES_CLIENT="$(cat "${CHARON_CLAIMED_DIR}/client" 2>/dev/null || true)"
    if [ "${FILES_CLIENT}" != "nimbus" ]; then
        echo "ERROR: .charon/vc-files holds the files of '${FILES_CLIENT}', not of nimbus. Set VC=vc-nimbus in .env and run docker compose up -d again." >&2
        exit 1
    fi

    # The earlier import is replaced from here on, so until this one is complete vc-files must not count on it.
    rm -f /opt/charon/vc-files/imported

    # Replace the keystores and settings, but keep the slashing protection DB
    # (validators/slashing_protection.sqlite3*).
    rm -rf "${VC_SECRETS_DIR}" "${VC_KEYS_DIR}"/0x*
    mkdir -p "${VC_KEYS_DIR}"

    # Copy validator keys to VC directory
    echo "Importing validator keys..."
    cp -r "${CHARON_KEYS_DIR}/secrets" "${VC_SECRETS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/validators"/0x* "${VC_KEYS_DIR}/"
    echo "Imported $(ls -d "${VC_KEYS_DIR}"/0x* | wc -l) keystores"

    # Copy proposer preferences config to VC directory: each validator's directory holds its settings beside its keystore
    echo "Importing proposer preferences config..."
    cp -r "${CHARON_CONFIG_DIR}/validators"/0x* "${VC_KEYS_DIR}/"
    echo "Imported proposer preferences config to ${VC_KEYS_DIR}"

    # Copy builder preferences config to VC directory: Nimbus takes it as flags only, so vc-flags.txt holds them with
    # the flags a distributed validator needs.
    echo "Importing builder preferences config as flags..."
    cp "${CHARON_CONFIG_DIR}/vc-flags.txt" "${VC_DATA_DIR}/"
    echo "Imported builder preferences config as flags from vc-flags.txt: Nimbus doesn't read a builder config file"

    # Nimbus runs from its own copy, .charon keeps none.
    # Tells vc-files that this client has an earlier import to start from, should writing the files fail later.
    echo "nimbus" >/opt/charon/vc-files/imported
    rm -rf "${CHARON_CLAIMED_DIR}"
else
    echo "Nothing to import in .charon/vc-files, starting with the validator keys and settings imported before"
fi

mapfile -t VC_FLAGS <"${VC_DATA_DIR}/vc-flags.txt"

exec /home/user/nimbus_validator_client \
  --data-dir="${VC_DATA_DIR}" \
  --beacon-node="${BEACON_NODE_ADDRESS}" \
  --metrics \
  --metrics-address=0.0.0.0 \
  "${VC_FLAGS[@]}"
