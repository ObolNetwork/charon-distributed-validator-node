#!/usr/bin/env bash

set -e

# The vc-files service leaves Prysm's wallet and proposer settings in .charon/vc-files before this starts. The
# wallet holds this node's key shares and its password file, so Prysm needs no import.
CHARON_KEYS_DIR="/opt/charon/vc-files/keys"
CHARON_CONFIG_DIR="/opt/charon/vc-files/config"
VC_DATA_DIR="/data/vc"
VC_KEYS_DIR="${VC_DATA_DIR}/prysm-wallet"

if [ -d "${CHARON_KEYS_DIR}" ]; then
    # vc-files writes the files for the client in VC, which can differ from the one the profiles start. Its layout
    # is not this client's, so stop before replacing any keys.
    FILES_CLIENT="$(cat /opt/charon/vc-files/client 2>/dev/null || true)"
    if [ "${FILES_CLIENT}" != "prysm" ]; then
        echo "ERROR: .charon/vc-files holds the files of '${FILES_CLIENT}', not of prysm. Set VC=vc-prysm in .env and run docker compose up -d again." >&2
        exit 1
    fi

    # Copy validator keys to VC directory
    echo "Importing validator keys..."
    rm -rf "${VC_KEYS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/prysm-wallet" "${VC_KEYS_DIR}"
    echo "Imported the wallet holding the validator keys to ${VC_KEYS_DIR}"

    # Copy proposer preferences config to VC directory
    # Copy builder preferences config to VC directory: Prysm takes both from its proposer settings file
    echo "Importing proposer and builder preferences config..."
    cp "${CHARON_CONFIG_DIR}/prysm-proposer-settings.json" "${VC_DATA_DIR}/"
    echo "Imported proposer and builder preferences config to ${VC_DATA_DIR}/prysm-proposer-settings.json"

    # Prysm runs from its own copy, .charon keeps none.
    rm -rf "${CHARON_KEYS_DIR}" "${CHARON_CONFIG_DIR}" /opt/charon/vc-files/client
    # Tells vc-files that this client has an earlier import to start from, should writing the files fail later.
    echo "prysm" >/opt/charon/vc-files/imported
else
    echo "Nothing to import in .charon/vc-files, starting with the validator keys and settings imported before"
fi

exec /app/cmd/validator/validator --wallet-dir="${VC_KEYS_DIR}" \
    --accept-terms-of-use=true \
    --datadir="${VC_DATA_DIR}" \
    --monitoring-host=0.0.0.0 \
    --beacon-rest-api-provider="${BEACON_NODE_ADDRESS}" \
    --beacon-rpc-provider="${BEACON_NODE_ADDRESS}" \
    --"${NETWORK}" \
    --proposer-settings-file="${VC_DATA_DIR}/prysm-proposer-settings.json" \
    --distributed \
    --enable-beacon-rest-api
