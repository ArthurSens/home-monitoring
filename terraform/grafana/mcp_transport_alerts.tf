locals {
  mcp_transport_alerts = {
    MCPTransportMetricsMissing = {
      expr        = <<-PROMQL
        up{job="home-monitoring/mcp-tunnel"} == 0
        or absent(up{job="home-monitoring/mcp-tunnel",mcp_service="fitness-mcp"})
        or absent(up{job="home-monitoring/mcp-tunnel",mcp_service="pluggy-mcp"})
        or absent(up{job="home-monitoring/mcp-tunnel",mcp_service="whatsapp-mcp"})
      PROMQL
      duration    = "5m"
      summary     = "MCP tunnel metrics are unavailable."
      description = "Cannot scrape tunnel metrics for {{ $labels.mcp_service }}. Check the container, Docker DNS and the Collector scrape target."
    }
    MCPPollingStalled = {
      expr        = "time() - max by (mcp_service) (commands_poll_last_successful_timestamp_seconds{job=\"home-monitoring/mcp-tunnel\"}) > 120"
      duration    = "2m"
      summary     = "MCP tunnel polling has stopped succeeding."
      description = "No successful poll for {{ $labels.mcp_service }} in over two minutes. Readiness alone does not prove that the tunnel can receive work."
    }
    MCPPollingErrorRateHigh = {
      expr        = "sum by (mcp_service) (rate(commands_poll_errors_total{job=\"home-monitoring/mcp-tunnel\"}[5m])) / sum by (mcp_service) (rate(commands_poll_cycles_total{job=\"home-monitoring/mcp-tunnel\"}[5m])) > 0.2"
      duration    = "5m"
      summary     = "MCP tunnel polling is repeatedly failing."
      description = "Over 20% of polling attempts for {{ $labels.mcp_service }} are failing. Inspect timeout, rate limit and upstream error categories."
    }
    MCPResponseUploadErrors = {
      expr        = "sum by (mcp_service) (increase(http_client_request_duration_seconds_count{job=\"home-monitoring/mcp-tunnel\",http_request_method=\"POST\",http_route=~\".*/response\",http_response_status_code!=\"200\"}[10m])) > 0"
      duration    = "2m"
      summary     = "MCP response upload attempts failed."
      description = "{{ $labels.mcp_service }} could not upload one or more response/progress attempts. A retry may recover delivery; inspect accepted final responses before repeating any write."
    }
    MCPResponsesUndelivered = {
      expr        = <<-PROMQL
        sum by (mcp_service) (commands_enqueued_total{job="home-monitoring/mcp-tunnel"})
        - (
          sum by (mcp_service) (command_end_to_end_latency_milliseconds_count{job="home-monitoring/mcp-tunnel",latency_type="poll_to_response"})
          or on (mcp_service)
          0 * sum by (mcp_service) (commands_enqueued_total{job="home-monitoring/mcp-tunnel"})
        ) > 0
      PROMQL
      duration    = "4m"
      summary     = "MCP commands have no accepted final response."
      description = "{{ $labels.mcp_service }} has received commands without final response/acknowledgement delivery for over four minutes. Inspect queue, workers and upload errors. This does not prove that a write failed; reconcile its idempotency key and stored state before retrying."
    }
    MCPDownstreamTransportErrors = {
      expr        = "sum by (mcp_service) (increase(command_end_to_end_latency_milliseconds_count{job=\"home-monitoring/mcp-tunnel\",latency_type=\"poll_to_response\",tunnel_service_status=~\"[45]..\"}[10m])) > 0"
      duration    = "2m"
      summary     = "MCP tunnel returned a transport error."
      description = "{{ $labels.mcp_service }} delivered an error response to the control plane. Inspect the local MCP process, protocol initialization and request deadlines."
    }
    FitnessTelemetryExportFailures = {
      # Logs travel independently of the app's failing OTLP exporter and catch
      # errors even when the exporter cannot report its own metrics.
      datasource_uid = var.loki_datasource_uid
      expr           = "sum(count_over_time({service_name=\"fitness-mcp\"} |= \"telemetry: export failed\" [5m])) >= 3"
      duration       = "5m"
      summary        = "Fitness telemetry export is repeatedly failing."
      description    = "At least three Fitness OTLP export failures per five minutes have persisted for five minutes. Correlate the sanitized signal/error_type logs with SDK exporter HTTP status metrics. Telemetry failure does not establish MCP operation failure."
    }
  }
}

resource "grafana_rule_group" "mcp_transport" {
  name             = "MCP tunnel transport and Fitness telemetry"
  folder_uid       = grafana_folder.homelab_operations_alerts.uid
  interval_seconds = 60

  dynamic "rule" {
    for_each = local.mcp_transport_alerts
    content {
      name           = rule.key
      condition      = "C"
      no_data_state  = "OK"
      exec_err_state = "Error"
      for            = rule.value.duration
      labels         = { severity = "warning", team = "homelab-operations", service = "mcp-transport" }
      annotations    = { summary = rule.value.summary, description = rule.value.description }

      data {
        ref_id         = "A"
        datasource_uid = lookup(rule.value, "datasource_uid", var.prometheus_datasource_uid)
        relative_time_range {
          from = 600
          to   = 0
        }
        model = jsonencode(merge(
          { expr = "(${rule.value.expr}) * 0 + 1", instant = true, refId = "A" },
          lookup(rule.value, "datasource_uid", var.prometheus_datasource_uid) == var.loki_datasource_uid ? { queryType = "instant" } : {}
        ))
      }
      data {
        ref_id         = "C"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 0
          to   = 0
        }
        model = jsonencode({ type = "math", expression = "$A > 0", refId = "C" })
      }
    }
  }
}
