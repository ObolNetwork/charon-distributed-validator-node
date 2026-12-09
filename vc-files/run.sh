#!/bin/sh

# Leaves what the selected validator client consumes in .charon/vc-files before it starts: its key shares in its
# layout with `charon alpha validator keys`, and its proposer settings and flags with `charon alpha validator config`.
# The validator client's run.sh moves them into its own data directory, so they only stay here until it starts.
# Every start of this service picks up the current proposer config.

set -e

CLIENT="${VC#vc-}"
NODE_DIR="/opt/charon/.charon"
PROPOSER_CONFIG_FILE="${NODE_DIR}/vc-config/proposer-config.json"
FILES_DIR="${NODE_DIR}/vc-files"

# Docker creates a missing .charon/vc-files as root when a container that mounts it starts first. Start as root only
# to create the directory and hand it to the charon user, then re-run this script as that user.
if [ "$(id -u)" = "0" ]; then
    mkdir -p "${FILES_DIR}"
    chown charon:charon "${FILES_DIR}"
    chmod 700 "${FILES_DIR}"
    HOME="$(getent passwd charon | cut -d: -f6)" exec setpriv --reuid=charon --regid=charon --init-groups "$0" "$@"
fi

if [ -z "${CLIENT}" ]; then
    echo "VC is not set, set it in .env to the validator client to write the files for"
    exit 1
fi

# Charon writes proposer-config.json once it reaches the beacon node, which takes minutes if that restarts too, wait
# for it. `docker compose up` waits for this service, so on a first start it can block that long.
WAITED=0
while [ ! -f "${PROPOSER_CONFIG_FILE}" ] && [ "${WAITED}" -lt 600 ]; do
    if [ $((WAITED % 30)) -eq 0 ]; then
        echo "Waiting for charon to write proposer-config.json, which it does once it reaches the beacon node (${WAITED}s of 600s)"
    fi
    sleep 2
    WAITED=$((WAITED + 2))
done

if [ ! -f "${PROPOSER_CONFIG_FILE}" ]; then
    echo "ERROR: charon did not write .charon/vc-config/proposer-config.json within 10 minutes, so it has not reached a beacon node." >&2
    echo "ERROR: check docker compose logs charon and the consensus client, then run docker compose up -d again." >&2
fi

# Start from empty directories, so files of removed validators or of a client used before are not kept. The
# directory itself stays, the validator clients mount it.
rm -rf "${FILES_DIR}/keys" "${FILES_DIR}/config" "${FILES_DIR}/client"

# Lighthouse's definitions name the keystores by absolute path under its data directory: /opt/data in its
# container, where its run.sh copies them. The other clients ignore --lighthouse-dir.
if charon alpha validator keys "${CLIENT}" \
    --output-dir="${FILES_DIR}/keys" \
    --validator-keys-dir="${NODE_DIR}/validator_keys" &&
    charon alpha validator config "${CLIENT}" \
        --output-dir="${FILES_DIR}/config" \
        --proposer-config-file="${PROPOSER_CONFIG_FILE}" \
        --validator-keys-dir="${NODE_DIR}/validator_keys" \
        --lighthouse-dir=/opt/data; then
    # Names the client the files are for: each client has its own layout, and its run.sh refuses another one's.
    echo "${CLIENT}" >"${FILES_DIR}/client"
    exit 0
fi

rm -rf "${FILES_DIR}/keys" "${FILES_DIR}/config" "${FILES_DIR}/client"

# A proposer config the client cannot take must not stop a validator client that ran before: it keeps what it
# imported then. Its run.sh records that import in the imported file.
if [ "$(cat "${FILES_DIR}/imported" 2>/dev/null)" = "${CLIENT}" ]; then
    echo "WARNING: writing the ${CLIENT} keys and proposer settings failed, the validator client starts with the ones it imported before"
    exit 0
fi

# Without an earlier import the validator client has nothing to start from, so stop here instead of letting it
# restart in a loop.
echo "ERROR: writing the ${CLIENT} keys and proposer settings failed and ${CLIENT} has no earlier import to start from." >&2
echo "ERROR: check the charon logs and .charon/vc-config/proposer-config.json, then run docker compose up -d again." >&2
exit 1
