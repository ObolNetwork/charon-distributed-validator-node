#!/bin/bash

set -e

# The vc-files service leaves Lighthouse's keystores, validator and builder definitions in .charon/vc-files/bundle before
# this starts, in Lighthouse's own layout: a directory per validator with its keystore, the passwords apart.
CHARON_BUNDLE_DIR="/opt/charon/vc-files/bundle"
CHARON_CLAIMED_DIR="/opt/charon/vc-files/claimed"
CHARON_KEYS_DIR="${CHARON_CLAIMED_DIR}/keys"
CHARON_CONFIG_DIR="${CHARON_CLAIMED_DIR}/config"
# The validator definitions name the keystores by their path here: --lighthouse-dir in vc-files/run.sh.
VC_DATA_DIR="/opt/data"
VC_KEYS_DIR="${VC_DATA_DIR}/validators"
VC_SECRETS_DIR="${VC_DATA_DIR}/secrets"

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
    if [ "${FILES_CLIENT}" != "lighthouse" ]; then
        echo "ERROR: .charon/vc-files holds the files of '${FILES_CLIENT}', not of lighthouse. Set VC=vc-lighthouse in .env and run docker compose up -d again." >&2
        exit 1
    fi

    # The earlier import is replaced from here on, so until this one is complete vc-files must not count on it.
    rm -f /opt/charon/vc-files/imported

    # Replace the keystores and definitions, but keep the slashing protection DB
    # (validators/slashing_protection.sqlite). validator_keys is where earlier versions copied the keystores.
    rm -rf "${VC_DATA_DIR}/validator_keys" "${VC_SECRETS_DIR}" "${VC_KEYS_DIR}"/0x*
    mkdir -p "${VC_KEYS_DIR}"

    # Copy validator keys to VC directory
    echo "Importing validator keys..."
    cp -r "${CHARON_KEYS_DIR}/secrets" "${VC_SECRETS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/validators"/0x* "${VC_KEYS_DIR}/"
    echo "Imported $(ls -d "${VC_KEYS_DIR}"/0x* | wc -l) keystores"

    # Copy proposer preferences config to VC directory
    echo "Importing proposer preferences config..."
    cp "${CHARON_CONFIG_DIR}/validators/validator_definitions.yml" "${VC_KEYS_DIR}/"
    echo "Imported proposer preferences config to ${VC_KEYS_DIR}/validator_definitions.yml"

    # Copy builder preferences config to VC directory
    echo "Importing builder preferences config..."
    cp "${CHARON_CONFIG_DIR}/validators/builder_definitions.yml" "${VC_KEYS_DIR}/"
    echo "Imported builder preferences config to ${VC_KEYS_DIR}/builder_definitions.yml"

    # Lighthouse runs from its own copy, .charon keeps none.
    rm -rf "${CHARON_CLAIMED_DIR}"
    # Tells vc-files that this client has an earlier import to start from, should writing the files fail later.
    echo "lighthouse" >/opt/charon/vc-files/imported
else
    echo "Nothing to import in .charon/vc-files, starting with the validator keys and settings imported before"
fi

exec lighthouse validator_client \
    --network "${NETWORK}" \
    --datadir "${VC_DATA_DIR}" \
    --beacon-nodes "${BEACON_NODE_ADDRESS}" \
    --disable-auto-discover \
    --init-slashing-protection \
    --metrics \
    --metrics-address 0.0.0.0 \
    --metrics-port 5064 \
    --distributed
