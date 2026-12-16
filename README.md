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

## Fitness MCP server

The Compose project runs the unified Garmin and Dietbox MCP server as `fitness-mcp`, using `fitness-mcp-tunnel:0.1.0` built from the sibling `../fitness-mcp` repository's `tunnel` target. The optional `../fitness-mcp/.tunnel.env` supplies the existing tunnel configuration; it is required at runtime.

Fitness reuses the external volume `fitness-mcp_fitness_data`, preserving its diet database and Garmin session. Its runtime key defaults to `../fitness-mcp/.secrets/tunnel_api_key`. If the existing Fitness tunnel uses another location, set `FITNESS_MCP_TUNNEL_API_KEY_FILE` in the gitignored root `.env` to the same path as `TUNNEL_API_KEY_FILE` in Fitness's `.tunnel.env`. The service runs as the image's `fitness` user; `FITNESS_TIMEZONE` defaults to `America/Sao_Paulo`.

Stop the original Fitness instance before starting it here so only one instance uses its tunnel and database:

```sh
docker compose --project-directory ../fitness-mcp --env-file ../fitness-mcp/.tunnel.env -f ../fitness-mcp/compose.yaml -f ../fitness-mcp/compose.tunnel.yaml stop fitness
docker compose up -d --no-deps fitness-mcp
curl -fsS http://127.0.0.1:8085/readyz
```

Retired standalone Garmin and Dietbox MCP containers should remain stopped. Preserve their historical data/session directories. The Garmin metric exporters remain separate services.

Fitness logs use rotated Docker JSON files for collection. Blackbox Exporter probes `http://fitness-mcp:8080/readyz` over Docker DNS, and the collector exports `probe_success` with `mcp_service=fitness-mcp` to Grafana Cloud. After changing the scrape configuration, validate it with the running collector image and restart the collector to load it.

Fitness also exports MCP server spans and operation duration metrics to
`http://otel-collector:4318` using OTLP HTTP/protobuf over the Compose network.
Compose enables `FITNESS_OTEL_ENABLED` and sets `OTEL_SERVICE_NAME=fitness-mcp`.
The collector adds `service.namespace=home-monitoring`,
`deployment.environment=homelab`, and `grafana.host.id=homelab`, then forwards
telemetry through its existing Grafana Cloud OTLP exporter. No new published
ports or application-side Cloud credentials are needed. Tool arguments, results,
and raw error messages are not captured by the Fitness instrumentation.

This requires a Fitness checkout containing
[fitness-mcp PR #5](https://github.com/ArthurSens/fitness-mcp/pull/5).
After updating the sibling checkout, rebuild and recreate only Fitness to enable
telemetry in the existing stack:

```sh
docker compose build fitness-mcp
docker compose up -d --no-deps fitness-mcp
docker compose ps fitness-mcp otel-collector
curl -fsS http://127.0.0.1:8085/readyz
docker compose logs --since=5m fitness-mcp
```

Make a read-only MCP call such as `connection_status` and allow at least one
metric export interval (60 seconds by default). In Grafana Cloud, filter traces
by `service.name=fitness-mcp` and look for `mcp.server.operation.duration` metrics
(the backend may normalize the metric name). Readiness probes alone do not
execute MCP tools or produce tool spans. Export failures are reported as generic
messages on stderr and do not fail MCP calls. To disable application OTLP,
set `FITNESS_OTEL_ENABLED` to `"false"` in Compose and recreate Fitness.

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
`mcp_server_operation_duration_seconds_count{service_name=~"fitness-mcp|pluggy-mcp|whatsapp-mcp"}`
in `grafanacloud-prom`, and traces by `resource.service.name` in
`grafanacloud-traces`. Metric export defaults to a 60-second interval, and trace
search indexing may take a little longer. Readiness probes alone do not execute
MCP tools. To disable a service's application telemetry, set its `*_OTEL_ENABLED`
value to `"false"` in Compose and recreate that service.

## MCP tunnel transport monitoring

The Collector also scrapes each tunnel client's `/metrics` every 15 seconds over Docker DNS (`fitness-mcp:8080`, `pluggy-mcp:8080`, `whatsapp-mcp:8080`). The `home-monitoring/mcp-tunnel` job retains transport metrics with the `mcp_service` label. Readiness does not prove successful polling or response delivery. Inspect last successful poll age, polling errors, queue/worker occupancy, accepted final responses and HTTP response upload attempts. Progress and final uploads share `/response`; use the `poll_to_response` histogram count to count accepted final responses/acknowledgements, and inspect `tunnel_service_status` for downstream transport errors.

Fitness runs `tunnel-client` 0.0.23 and enables the pinned Go SDK's experimental `OTEL_GO_X_OBSERVABILITY` metrics. Its `otel_sdk_exporter_operation_duration_seconds_count` includes exporter type, HTTP status and error category. Endpoint attributes are filtered out. Sanitized stderr diagnostics distinguish metrics/traces and timeout, DNS, connection, EOF, TLS or collector rejection without exposing raw errors. A telemetry error does not establish an MCP operation failure.

Terraform's `mcp_transport_alerts.tf` covers missing scrapes, stalled or repeatedly failing polling, upload errors, commands without accepted final responses, downstream transport errors and Fitness telemetry export failures. These warning alerts use the existing Homelab Operations routing. An undelivered response may follow a committed write: reconcile idempotency and stored state before retrying.

After changing the scrape configuration, validate it with the running Collector image and recreate only the Collector to reload it. Rebuild Fitness from the sibling checkout containing the tunnel-client 0.0.23 update before enabling its SDK diagnostics.

## Verification

```sh
go run scripts/verify-local-stack.go --no-start
```

The verifier checks collection services, health endpoints, and new successful exports for all four signals. Omit `--no-start` to start the collectors and platform exporters first. Backend queries in Grafana Cloud provide additional confirmation of stored telemetry.

CI validates Compose, Alloy, and the complete collector configuration, building the custom collector image once. Terraform, dashboard, and security checks run in their existing workflows. End-to-end ingestion checks run locally against Grafana Cloud; CI does not start a telemetry stack or emulate Cloud ingestion.

## Dashboards and alerts

Dashboard JSON remains under `grafana/provisioning/dashboards/home/` for [Grafana Cloud Git Sync](https://grafana.com/docs/grafana-cloud/as-code/observability-as-code/git-sync/).

Terraform under `terraform/grafana/` defines Grafana Cloud host/collector alerts, notification routing, and export SLOs. Apply from that directory when rolling out alert changes. Retired local Loki storage alerts are removed. Profiles use Alloy's forwarding metrics rather than the collector's OTLP profile counters.
