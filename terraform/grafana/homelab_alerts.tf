# Host and collector alerts are evaluated in Grafana Cloud.
locals {
  homelab_alerts = {
    DiskUsage = {
      expr        = "avg(100 - ((node_filesystem_avail_bytes * 100) / node_filesystem_size_bytes)) > 95"
      duration    = "5m"
      labels      = { "severity" : "warning", "team" : "homelab-operations" }
      annotations = { "description" : "Disk usage is almost full." }
    }
    PowerSupplyOff = {
      expr        = "node_power_supply_online == 0"
      duration    = "30m"
      labels      = { "severity" : "critical", "team" : "homelab-operations" }
      annotations = { "description" : "Notebook is not charging for way too long." }
    }
    HardwareHeatingUp = {
      expr        = "node_hwmon_temp_celsius > node_hwmon_temp_crit_celsius * 0.8"
      duration    = "5m"
      labels      = { "severity" : "critical", "team" : "homelab-operations" }
      annotations = { "description" : "Hardware is heating up. Get the f*** out of the sun." }
    }
    OTelCollectorExporterQueueHigh = {
      expr        = "(\n  sum by (exporter, data_type) (otelcol_exporter_queue_size)\n  /\n  sum by (exporter, data_type) (otelcol_exporter_queue_capacity)\n) > 0.7"
      duration    = "5m"
      labels      = { "severity" : "warning", "service" : "otel-collector", "team" : "homelab-operations" }
      annotations = { "description" : "OpenTelemetry Collector exporter {{ $labels.exporter }} {{ $labels.data_type }} queue is above 70% capacity.", "summary" : "Collector exporter queue is filling." }
    }
    OTelCollectorExporterQueueAlmostFull = {
      expr        = "(\n  sum by (exporter, data_type) (otelcol_exporter_queue_size)\n  /\n  sum by (exporter, data_type) (otelcol_exporter_queue_capacity)\n) > 0.9"
      duration    = "2m"
      labels      = { "severity" : "critical", "service" : "otel-collector", "team" : "homelab-operations" }
      annotations = { "description" : "OpenTelemetry Collector exporter {{ $labels.exporter }} {{ $labels.data_type }} queue is above 90% capacity. Data loss is likely if the destination does not recover.", "summary" : "Collector exporter queue is almost full." }
    }
    OTelCollectorLogExportFailures = {
      expr        = "sum by (exporter) (rate(otelcol_exporter_send_failed_log_records_total[5m])) > 0"
      duration    = "5m"
      labels      = { "severity" : "warning", "service" : "otel-collector", "team" : "homelab-operations" }
      annotations = { "description" : "OpenTelemetry Collector exporter {{ $labels.exporter }} is failing to send log records.", "summary" : "Collector log export failures detected." }
    }
    OTelCollectorLogEnqueueFailures = {
      expr        = "sum by (exporter) (rate(otelcol_exporter_enqueue_failed_log_records_total[5m])) > 0"
      duration    = "1m"
      labels      = { "severity" : "critical", "service" : "otel-collector", "team" : "homelab-operations" }
      annotations = { "description" : "OpenTelemetry Collector exporter {{ $labels.exporter }} failed to enqueue log records. The sending queue is likely full and log records are being dropped.", "summary" : "Collector is dropping logs before export." }
    }
  }
}

resource "grafana_rule_group" "homelab" {
  name             = "Host and telemetry collection"
  folder_uid       = grafana_folder.homelab_operations_alerts.uid
  interval_seconds = 60

  dynamic "rule" {
    for_each = local.homelab_alerts
    content {
      name           = rule.key
      condition      = "C"
      no_data_state  = "OK"
      exec_err_state = "Error"
      for            = rule.value.duration
      labels         = rule.value.labels
      annotations    = rule.value.annotations

      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_datasource_uid
        relative_time_range {
          from = 300
          to   = 0
        }
        model = jsonencode({
          # A matching comparison can return zero (for example, power offline).
          # Normalize every matching series to one before Grafana's condition.
          expr    = "(${rule.value.expr}) * 0 + 1"
          instant = true
          refId   = "A"
        })
      }
      data {
        ref_id         = "C"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 0
          to   = 0
        }
        model = jsonencode({
          type       = "math"
          expression = "$A > 0"
          refId      = "C"
        })
      }
    }
  }
}
