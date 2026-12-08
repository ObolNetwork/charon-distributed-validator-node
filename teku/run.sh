#!/bin/bash

# Docker creates missing bind mount directories as root. Start as root only to
# hand /home/data to uid 1000, then re-run this script as uid 1000.
if [ "$(id -u)" = "0" ]; then
  chown -R 1000:1000 /home/data
  chmod 700 /home/data
  HOME="$(getent passwd 1000 | cut -d: -f6)" exec setpriv --reuid=1000 --regid=1000 --init-groups "$0" "$@"
fi

# Charon writes proposer-config.json once it reaches the beacon node, which takes minutes if that restarts too, wait for it.
PROPOSER_CONFIG_FILE="/opt/charon/node/vc-config/proposer-config.json"
for _ in $(seq 300); do
    [[ -f "${PROPOSER_CONFIG_FILE}" ]] && break
    sleep 2
done

# Render Teku's proposer config from the charon-generated canonical config when available:
# entries only carry fields diverging from default_config, absent fields fall back to it.
# Otherwise fall back to a zero default fee recipient, which charon overrides pre-gloas.
PROPOSER_CONFIG=()
if [[ -f "${PROPOSER_CONFIG_FILE}" ]]; then
    echo "proposer-config.json found, rendering teku proposer config"
    jq --argjson enabled "${BUILDER_API_ENABLED}" '
        .default_config as $d |
        {
            proposer_config: (.proposer_config | map_values({
                fee_recipient: (.fee_recipient // $d.fee_recipient),
                builder: {enabled: $enabled, gas_limit: (.gas_limit // $d.gas_limit)}
            })),
            default_config: {
                fee_recipient: $d.fee_recipient,
                builder: {enabled: $enabled, gas_limit: $d.gas_limit}
            }
        }' "${PROPOSER_CONFIG_FILE}" >/tmp/teku-proposer-config.json
    PROPOSER_CONFIG+=(--validators-proposer-config="/tmp/teku-proposer-config.json")
else
    echo "proposer-config.json not found, running with zero default fee recipient"
    PROPOSER_CONFIG+=(--validators-proposer-default-fee-recipient="0x0000000000000000000000000000000000000000")
fi

# From the gloas fork, Teku signs builder request auths for the builders in --builder-urls one
# epoch ahead for charon to aggregate. Its builder settings are global, so per-builder overrides
# don't apply.
BUILDER_ARGS=()
if [[ "${BUILDER_API_ENABLED}" == "true" && -f "${PROPOSER_CONFIG_FILE}" ]] && jq -e '.default_config.builder.builders[0]' "${PROPOSER_CONFIG_FILE}" >/dev/null; then
    builder() { jq -r ".default_config.builder.$1" "${PROPOSER_CONFIG_FILE}"; }
    BUILDER_ARGS=(
        --builder-urls="$(jq -r '[.default_config.builder.builders[].url] | join(",")' "${PROPOSER_CONFIG_FILE}")"
        --builder-min-bid="$(builder min_bid)"
        --builder-boost-factor="$(builder builder_boost_factor)"
        --builder-max-execution-payment="$(builder max_execution_payment)"
    )
fi

exec /opt/teku/bin/teku validator-client \
    --beacon-node-api-endpoint "${BEACON_NODE_ADDRESS}" \
    --network="${NETWORK}" \
    --data-base-path=/home/data \
    --validator-keys="/opt/charon/validator_keys:/opt/charon/validator_keys" \
    --validators-keystore-locking-enabled false \
    --validators-external-signer-slashing-protection-enabled true \
    --validators-builder-registration-default-enabled "${BUILDER_API_ENABLED}" \
    --Xobol-dvt-integration-enabled true \
    --Xvalidator-client-beacon-api-executor-threads=50 \
    --metrics-enabled=true \
    --metrics-interface=0.0.0.0 \
    --metrics-port=8008 \
    --metrics-host-allowlist="*" \
    "${PROPOSER_CONFIG[@]}" \
    "${BUILDER_ARGS[@]}"
