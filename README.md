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

## Verification

```sh
go run scripts/verify-local-stack.go --no-start
```

The verifier checks collection services, health endpoints, and new successful exports for all four signals. Omit `--no-start` to start the collectors and platform exporters first. Backend queries in Grafana Cloud provide additional confirmation of stored telemetry.

CI validates Compose, Alloy, and the complete collector configuration, building the custom collector image once. Terraform, dashboard, and security checks run in their existing workflows. End-to-end ingestion checks run locally against Grafana Cloud; CI does not start a telemetry stack or emulate Cloud ingestion.

## Dashboards and alerts

Dashboard JSON remains under `grafana/provisioning/dashboards/home/` for [Grafana Cloud Git Sync](https://grafana.com/docs/grafana-cloud/as-code/observability-as-code/git-sync/).

Terraform under `terraform/grafana/` defines Grafana Cloud host/collector alerts, notification routing, and export SLOs. Apply from that directory when rolling out alert changes. Retired local Loki storage alerts are removed. Profiles use Alloy's forwarding metrics rather than the collector's OTLP profile counters.

## Migration from local storage

Recreate `otel-collector` and start `alloy` before stopping the retired `prometheus`, `loki`, `tempo`, `pyroscope`, `grafana`, and `alertmanager` containers. Their service definitions and provisioning have been removed. Remove those specific containers after checking Cloud ingestion; avoid a stack-wide shutdown.

Existing `prometheus/storage`, `loki/storage`, `tempo/storage`, `pyroscope/storage`, and `grafana/storage` directories are deliberately retained on disk. Historical local data is not uploaded to Cloud by this change. Delete it separately only when no longer needed. Local rule definitions have moved to Terraform and require an apply before Grafana Cloud evaluates them.
