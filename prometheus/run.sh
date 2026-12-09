#!/bin/sh

if [ -z "$SERVICE_OWNER" ]
then
  if [ -n "$CLUSTER_NAME" ] && [ -n "$CLUSTER_PEER" ]; then
    export SERVICE_OWNER="${CLUSTER_NAME}-${CLUSTER_PEER}"
  else
    export SERVICE_OWNER="unknown"
  fi
fi

# Compose puts the token in a file; the variable still works if an override file sets it.
TOKEN_FILE="/run/prom_remote_write_token"
if [ -z "$PROM_REMOTE_WRITE_TOKEN" ] && [ -f "$TOKEN_FILE" ]; then
  PROM_REMOTE_WRITE_TOKEN="$(cat "$TOKEN_FILE")"
  PROM_REMOTE_WRITE_TOKEN="${PROM_REMOTE_WRITE_TOKEN#token=}"
fi

if [ -z "$PROM_REMOTE_WRITE_TOKEN" ]
then
  echo "\$PROM_REMOTE_WRITE_TOKEN variable is empty" >&2
  exit 1
fi

sed -e "s|\$PROM_REMOTE_WRITE_TOKEN|${PROM_REMOTE_WRITE_TOKEN}|g" \
    -e "s|\$SERVICE_OWNER|${SERVICE_OWNER}|g" \
    -e "s|\$CLUSTER_NAME|${CLUSTER_NAME}|g" \
    -e "s|\$CLUSTER_PEER|${CLUSTER_PEER}|g" \
    -e "s|\$ALERT_DISCORD_IDS|${ALERT_DISCORD_IDS}|g" \
    /etc/prometheus/prometheus.yml.example > /tmp/prometheus.yml

/bin/prometheus \
  --config.file=/tmp/prometheus.yml
