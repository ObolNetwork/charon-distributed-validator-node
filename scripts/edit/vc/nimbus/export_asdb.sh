#!/usr/bin/env bash

# Script to export Nimbus validator anti-slashing database to EIP-3076 format.
#
# This script is run by continuing operators before the replace-operator ceremony.
# It exports the slashing protection database using a temporary container
# to a JSON file that can be updated and re-imported after the ceremony.
#
# Usage: export_asdb.sh [--data-dir <path>] [--output-file <path>]
#
# Options:
#   --data-dir      Path to Nimbus data directory (default: ./data/nimbus)
#   --output-file   Path for exported slashing protection JSON (default: ./asdb-export/slashing-protection.json)
#
# Requirements:
#   - .env file must exist with NETWORK variable set
#   - vc-nimbus container must be STOPPED (to avoid database locking)
#   - docker and docker compose must be available

set -euo pipefail

# Default values
DATA_DIR="./data/nimbus"
OUTPUT_FILE="./asdb-export/slashing-protection.json"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --data-dir)
            DATA_DIR="$2"
            shift 2
            ;;
        --output-file)
            OUTPUT_FILE="$2"
            shift 2
            ;;
        *)
            echo "Error: Unknown argument '$1'" >&2
            echo "Usage: $0 [--data-dir <path>] [--output-file <path>]" >&2
            exit 1
            ;;
    esac
done

# Check if .env file exists
if [ ! -f .env ]; then
    echo "Error: .env file not found in current directory" >&2
    echo "Please ensure you are running this script from the repository root" >&2
    exit 1
fi

# Preserve COMPOSE_FILE and COMPOSE_PROJECT_NAME if already set (e.g., by test scripts)
SAVED_COMPOSE_FILE="${COMPOSE_FILE:-}"
SAVED_COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-}"

# Source .env to get NETWORK
source .env

# Restore COMPOSE_FILE and COMPOSE_PROJECT_NAME if they were set before sourcing .env
if [ -n "$SAVED_COMPOSE_FILE" ]; then
    export COMPOSE_FILE="$SAVED_COMPOSE_FILE"
fi
if [ -n "$SAVED_COMPOSE_PROJECT_NAME" ]; then
    export COMPOSE_PROJECT_NAME="$SAVED_COMPOSE_PROJECT_NAME"
fi

# Check if NETWORK is set
if [ -z "${NETWORK:-}" ]; then
    echo "Error: NETWORK variable not set in .env file" >&2
    echo "Please set NETWORK (e.g., mainnet, hoodi, sepolia) in your .env file" >&2
    exit 1
fi

echo "Exporting anti-slashing database for Nimbus validator client"
echo "Network: $NETWORK"
echo "Data directory: $DATA_DIR"
echo "Output file: $OUTPUT_FILE"
echo ""

# Check if vc-nimbus container is running (it should be stopped to avoid DB locking)
if docker compose ps --format '{{.Status}}' vc-nimbus 2>/dev/null | grep -qi running; then
    echo "Error: vc-nimbus container is still running" >&2
    echo "Please stop the validator client before exporting:" >&2
    echo "  docker compose stop vc-nimbus" >&2
    exit 1
fi

# Make paths absolute for docker bind mount
if [[ "$OUTPUT_FILE" != /* ]]; then
    OUTPUT_FILE="$(pwd)/$OUTPUT_FILE"
fi
OUTPUT_DIR=$(dirname "$OUTPUT_FILE")

# Create output directory if it doesn't exist
mkdir -p "$OUTPUT_DIR"

echo "Exporting slashing protection data using vc-nimbus container..."

# Note: slashingdb commands are in nimbus_beacon_node, not nimbus_validator_client. So this runs the beacon node
# image, with the tag and the data directory of the vc-nimbus service, in a temporary container without network.
# Root as vc-nimbus starts: vc-nimbus hands its data directory back to uid 1000 on its next start.
VC_NIMBUS_CONFIG="$(docker compose --profile vc-nimbus config --format json | jq '.services["vc-nimbus"]')"
NIMBUS_BN_IMAGE="$(echo "$VC_NIMBUS_CONFIG" | jq -r '.image' | sed 's|nimbus-validator-client|nimbus-eth2|')"
NIMBUS_DATA_DIR="$(echo "$VC_NIMBUS_CONFIG" | jq -r '.volumes[] | select(.target == "/home/user/data") | .source')"

if [ -z "$NIMBUS_BN_IMAGE" ] || [ -z "$NIMBUS_DATA_DIR" ]; then
    echo "Error: could not read the image and data directory of vc-nimbus from docker compose config" >&2
    exit 1
fi

# Export slashing protection data. Nimbus requires --data-dir BEFORE the subcommand.
if ! docker run --rm --user root --network none \
    -v "$NIMBUS_DATA_DIR":/home/user/data \
    -v "$OUTPUT_DIR":/tmp/asdb-export \
    "$NIMBUS_BN_IMAGE" --data-dir=/home/user/data slashingdb export /tmp/asdb-export/slashing-protection.json; then
    echo "Error: Failed to export slashing protection from vc-nimbus" >&2
    exit 1
fi

# Fix file ownership (docker creates it as root)
EXPORTED_FILE="$OUTPUT_DIR/slashing-protection.json"
if [ -f "$EXPORTED_FILE" ]; then
    sudo chown "$(id -u):$(id -g)" "$EXPORTED_FILE"
fi

# Move file to expected output path if not already there
if [ "$EXPORTED_FILE" != "$OUTPUT_FILE" ]; then
    mv "$EXPORTED_FILE" "$OUTPUT_FILE"
fi

# Validate the exported JSON
if ! jq empty "$OUTPUT_FILE" 2>/dev/null; then
    echo "Error: Exported file is not valid JSON" >&2
    exit 1
fi

echo ""
echo "✓ Successfully exported anti-slashing database"
echo "  Output file: $OUTPUT_FILE"
echo ""
echo "You can now proceed with the replace-operator ceremony."
