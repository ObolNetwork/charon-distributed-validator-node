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

sed -e "s|\$PROM_REMOTE_WRITE_TOKEN|${PROM_REMOTE_WRITE_TOKEN}|g" \
    -e "s|\$SERVICE_OWNER|${SERVICE_OWNER}|g" \
    -e "s|\$CLUSTER_NAME|${CLUSTER_NAME}|g" \
    -e "s|\$CLUSTER_PEER|${CLUSTER_PEER}|g" \
    -e "s|\$ALERT_DISCORD_IDS|${ALERT_DISCORD_IDS}|g" \
    /etc/prometheus/prometheus.yml.example > /tmp/prometheus.yml

# The token is the switch for sending metrics to Obol: without one, Prometheus only serves the local Grafana.
if [ -z "$PROM_REMOTE_WRITE_TOKEN" ]
then
  echo "WARN: PROM_REMOTE_WRITE_TOKEN is not set, metrics stay local and are not sent to Obol." >&2
  echo "WARN: Obol's hosted dashboards and alerts need a token, ask the Obol team for one." >&2
  # Remove the remote_write section, everything from its comment up to scrape_configs.
  sed -i -e '/^# run.sh removes this section/,/^scrape_configs:/{/^scrape_configs:/!d;}' /tmp/prometheus.yml
fi

/bin/prometheus \
  --config.file=/tmp/prometheus.yml
