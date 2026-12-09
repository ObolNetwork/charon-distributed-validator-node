#!/bin/bash

set -e

# The vc-files service leaves Teku's keystores and proposer config in .charon/vc-files/bundle before this starts.
CHARON_BUNDLE_DIR="/opt/charon/vc-files/bundle"
CHARON_CLAIMED_DIR="/opt/charon/vc-files/claimed"
CHARON_KEYS_DIR="${CHARON_CLAIMED_DIR}/keys"
CHARON_CONFIG_DIR="${CHARON_CLAIMED_DIR}/config"
VC_DATA_DIR="/home/data"
VC_KEYS_DIR="${VC_DATA_DIR}/keystores"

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
    if [ "${FILES_CLIENT}" != "teku" ]; then
        echo "ERROR: .charon/vc-files holds the files of '${FILES_CLIENT}', not of teku. Set VC=vc-teku in .env and run docker compose up -d again." >&2
        exit 1
    fi

    # The earlier import is replaced from here on, so until this one is complete vc-files must not count on it.
    rm -f /opt/charon/vc-files/imported

    # Copy validator keys to VC directory
    echo "Importing validator keys..."
    rm -rf "${VC_KEYS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/keystores" "${VC_KEYS_DIR}"
    echo "Imported $(ls "${VC_KEYS_DIR}"/*.json | wc -l) keystores"

    # Copy proposer preferences config to VC directory
    # Copy builder preferences config to VC directory: Teku takes both from its proposer config file
    echo "Importing proposer and builder preferences config..."
    cp "${CHARON_CONFIG_DIR}/teku-proposer-config.json" "${VC_DATA_DIR}/"
    echo "Imported proposer and builder preferences config to ${VC_DATA_DIR}/teku-proposer-config.json"

    # Teku runs from its own copy, .charon keeps none.
    rm -rf "${CHARON_CLAIMED_DIR}"
    # Tells vc-files that this client has an earlier import to start from, should writing the files fail later.
    echo "teku" >/opt/charon/vc-files/imported
else
    echo "Nothing to import in .charon/vc-files, starting with the validator keys and settings imported before"
fi

exec /opt/teku/bin/teku validator-client \
    --beacon-node-api-endpoint "${BEACON_NODE_ADDRESS}" \
    --network="${NETWORK}" \
    --data-base-path="${VC_DATA_DIR}" \
    --validator-keys="${VC_KEYS_DIR}:${VC_KEYS_DIR}" \
    --validators-keystore-locking-enabled false \
    --validators-external-signer-slashing-protection-enabled true \
    --validators-builder-registration-default-enabled "${BUILDER_API_ENABLED}" \
    --validators-proposer-config="${VC_DATA_DIR}/teku-proposer-config.json" \
    --Xvalidator-client-beacon-api-executor-threads=50 \
    --metrics-enabled=true \
    --metrics-interface=0.0.0.0 \
    --metrics-port=8008 \
    --metrics-host-allowlist="*" \
    --Xobol-dvt-integration-enabled=true
