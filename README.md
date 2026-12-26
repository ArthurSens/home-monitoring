# Home Monitoring

This Docker Compose stack collects home telemetry and sends it to Grafana Cloud. Metrics, logs, traces, profiles, dashboards, and alert evaluation use Grafana Cloud; there are no local telemetry databases.

## Collection

- The custom OpenTelemetry Collector scrapes Node Exporter, Blackbox Exporter, Garmin exporters, and collector self metrics. It receives application OTLP, tails Docker container logs, enriches service identity, and exports metrics, logs, and traces to the Grafana Cloud OTLP gateway.
- Grafana Alloy scrapes Go CPU, allocation, heap, and goroutine profiles from Node Exporter, Blackbox Exporter, the collector, Alloy, and maintainer-cockpit. It sends them directly to Grafana Cloud Profiles using the native Pyroscope protocol.
- maintainer-cockpit and its Caddy proxy remain local, including their application data volumes.

The collector distribution is built from `opentelemetry-collector/builder-config.yaml`:

```sh
make otelcol-check
make otelcol-image
docker compose up -d
```

Existing secret files `secrets/grafana-cloud-instance-id` and `secrets/grafana-cloud-api-token` authenticate OTLP ingestion. Alloy uses the same token, which must include `profiles:write`. Its profile tenant ID is distinct from the OTLP instance ID. Compose defaults point to the arthursilvasens stack; override `GRAFANA_CLOUD_OTLP_ENDPOINT`, `GRAFANA_CLOUD_PROFILES_URL`, and `GRAFANA_CLOUD_PROFILES_USERNAME` for another stack.

Only diagnostic endpoints are published for collection: collector metrics on `127.0.0.1:8888`, collector health on `127.0.0.1:13133`, and Alloy on `127.0.0.1:12345`. Services send OTLP to `otel-collector:4317` or `otel-collector:4318` over the Compose network.

## Fitness Cloud

Fitness has moved to Fitness Cloud. This stack no longer runs the local
Fitness MCP server or scrapes its tunnel and readiness endpoints. Use Fitness
Cloud for Garmin and food diary operations; its availability is independent
of this Mac. The Garmin metric exporters remain separate local services.

## Pluggy and WhatsApp MCP servers

The stack also runs `pluggy-mcp` from `../meu-pluggy-mcp` and `whatsapp-mcp`
from `../meu-whats-mcp`. Pluggy loads its optional sibling `.tunnel.env` for
the existing tunnel ID, and mounts `../meu-pluggy-mcp/.env` as a read-only
Docker secret. WhatsApp loads its optional sibling `.env` for its existing
tunnel and application settings.
Tunnel API keys are mounted from each sibling repository's
`.secrets/tunnel_api_key`; no credential values belong in this repository.
Use the existing tunnel configuration and stop any original standalone instances
before starting these services, so only one container owns each tunnel/session.

WhatsApp reuses external volumes `meu-whatsapp_whatsapp-data` and
`meu-whatsapp_whisper-models`. Preserve them to retain pairing and the model
cache; create those named volumes before starting a fresh installation. Its
existing transcription and document services run on separate internal networks,
with no published ports. Their aliases preserve the application's local endpoint
names. The model download job exiting with code 0 is expected. MCP readiness is
published only on localhost:8080 (WhatsApp) and localhost:8081 (Pluggy).

Compose enables `PLUGGY_OTEL_ENABLED=true` and `WHATSAPP_OTEL_ENABLED=true`,
with service names `pluggy-mcp` and `whatsapp-mcp`. Both send OTLP HTTP/protobuf
to `http://otel-collector:4318`. The existing collector adds home-monitoring and
homelab identity and forwards metrics and traces to Grafana Cloud. Tool arguments,
results, and raw exception messages are never captured by this instrumentation.
Container logs and Docker-DNS readiness probes use the existing collection paths.

Update the sibling checkouts to include their MCP telemetry implementations,
then rebuild and recreate only the affected services:

```sh
docker compose build pluggy-mcp whatsapp-mcp
docker compose up -d --no-deps pluggy-mcp whatsapp-mcp
docker compose ps pluggy-mcp whatsapp-mcp otel-collector
```

For a fresh stack, start `whatsapp-audio-model`, `whatsapp-transcription`, and
`whatsapp-documents` first (or omit `--no-deps` for WhatsApp). The command above
assumes the existing sidecars are healthy. Rebuilding the images is required;
recreating containers alone does not add instrumentation to an older binary.

After a read-only MCP tool call, use GCX context `arthursilvasens` to query
`mcp_server_operation_duration_seconds_count{service_name=~"pluggy-mcp|whatsapp-mcp"}`
in `grafanacloud-prom`, and traces by `resource.service.name` in
`grafanacloud-traces`. Metric export defaults to a 60-second interval, and trace
search indexing may take a little longer. Readiness probes alone do not execute
MCP tools. To disable a service's application telemetry, set its `*_OTEL_ENABLED`
value to `"false"` in Compose and recreate that service.

## Verification

```sh
go run scripts/verify-local-stack.go --no-start
```

The verifier checks collection services, health endpoints, and new successful exports for all four signals. Omit `--no-start` to start the collectors and platform exporters first. Backend queries in Grafana Cloud provide additional confirmation of stored telemetry.

CI validates Compose, Alloy, and the complete collector configuration, building the custom collector image once. Terraform, dashboard, and security checks run in their existing workflows. End-to-end ingestion checks run locally against Grafana Cloud; CI does not start a telemetry stack or emulate Cloud ingestion.

## Dashboards and alerts

Dashboard JSON remains under `grafana/provisioning/dashboards/home/` for [Grafana Cloud Git Sync](https://grafana.com/docs/grafana-cloud/as-code/observability-as-code/git-sync/).

Terraform under `terraform/grafana/` defines Grafana Cloud host/collector alerts, notification routing, and export SLOs. Apply from that directory when rolling out alert changes. Retired local Loki storage alerts are removed. Profiles use Alloy's forwarding metrics rather than the collector's OTLP profile counters.
