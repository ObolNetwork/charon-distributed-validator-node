#!/bin/sh

set -e

# The vc-files service leaves Lodestar's keystores and proposer settings in .charon/vc-files/bundle before this starts.
CHARON_BUNDLE_DIR="/opt/charon/vc-files/bundle"
CHARON_CLAIMED_DIR="/opt/charon/vc-files/claimed"
CHARON_KEYS_DIR="${CHARON_CLAIMED_DIR}/keys"
CHARON_CONFIG_DIR="${CHARON_CLAIMED_DIR}/config"
VC_DATA_DIR="/opt/data"
VC_KEYS_DIR="${VC_DATA_DIR}/keystores"
VC_SECRETS_DIR="${VC_DATA_DIR}/secrets"

# Remove the cache and the locks a killed Lodestar leaves behind, to avoid keystore locking issues.
rm -rf "${VC_DATA_DIR}/cache" "${VC_KEYS_DIR}"/*/voting-keystore.json.lock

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
    if [ "${FILES_CLIENT}" != "lodestar" ]; then
        echo "ERROR: .charon/vc-files holds the files of '${FILES_CLIENT}', not of lodestar. Set VC=vc-lodestar in .env and run docker compose up -d again." >&2
        exit 1
    fi

    # The earlier import is replaced from here on, so until this one is complete vc-files must not count on it.
    rm -f /opt/charon/vc-files/imported

    # Copy validator keys to VC directory
    echo "Importing validator keys..."
    rm -rf "${VC_KEYS_DIR}" "${VC_SECRETS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/keystores" "${VC_KEYS_DIR}"
    cp -r "${CHARON_KEYS_DIR}/secrets" "${VC_SECRETS_DIR}"
    echo "Imported $(ls "${VC_KEYS_DIR}" | wc -l) keystores"

    # Copy proposer preferences config to VC directory
    # Copy builder preferences config to VC directory: Lodestar takes both from its proposer settings file
    echo "Importing proposer and builder preferences config..."
    cp "${CHARON_CONFIG_DIR}/lodestar-proposer-settings.yml" "${VC_DATA_DIR}/"
    echo "Imported proposer and builder preferences config to ${VC_DATA_DIR}/lodestar-proposer-settings.yml"

    # Lodestar runs from its own copy, .charon keeps none.
    rm -rf "${CHARON_CLAIMED_DIR}"
    # Tells vc-files that this client has an earlier import to start from, should writing the files fail later.
    echo "lodestar" >/opt/charon/vc-files/imported
else
    echo "Nothing to import in .charon/vc-files, starting with the validator keys and settings imported before"
fi

# --payloadLocal: charon expects the stateful gloas block form, the payload kept on the beacon node.
# --builder.selection=maxprofit: Lodestar applies the boost factor of the proposer settings file only with it.
# --allowDangerousTrustedPayments: Lodestar refuses to start on a builder max execution payment above 0 in the
# proposer settings without it. The cluster's proposer config sets that value, so it is allowed here.
exec node /usr/app/packages/cli/bin/lodestar validator \
    --dataDir="${VC_DATA_DIR}" \
    --keystoresDir="${VC_KEYS_DIR}" \
    --secretsDir="${VC_SECRETS_DIR}" \
    --network="${NETWORK}" \
    --metrics=true \
    --metrics.address="0.0.0.0" \
    --metrics.port=5064 \
    --beaconNodes="${BEACON_NODE_ADDRESS}" \
    --builder.selection=maxprofit \
    --proposerSettingsFile="${VC_DATA_DIR}/lodestar-proposer-settings.yml" \
    --distributed \
    --payloadLocal=true \
    --allowDangerousTrustedPayments
