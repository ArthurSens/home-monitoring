locals {
  collector_export_slos = {
    metrics = {
      display_name   = "metric"
      sent_metric    = "otelcol_exporter_sent_metric_points_total"
      failed_metrics = "otelcol_exporter_(send_failed|enqueue_failed)_metric_points_total"
      selector       = "exporter=\"otlp_http/grafana_cloud\""
    }
    logs = {
      display_name   = "log"
      sent_metric    = "otelcol_exporter_sent_log_records_total"
      failed_metrics = "otelcol_exporter_(send_failed|enqueue_failed)_log_records_total"
      selector       = "exporter=\"otlp_http/grafana_cloud\""
    }
    traces = {
      display_name   = "trace"
      sent_metric    = "otelcol_exporter_sent_spans_total"
      failed_metrics = "otelcol_exporter_(send_failed|enqueue_failed)_spans_total"
      selector       = "exporter=\"otlp_http/grafana_cloud\""
    }
    profiles = {
      display_name   = "profile"
      sent_metric    = "pyroscope_write_sent_profiles_total"
      failed_metrics = "pyroscope_write_dropped_profiles_total"
      selector       = "component_id=\"pyroscope.write.grafana_cloud\""
    }
  }
}

resource "grafana_slo" "collector_export" {
  for_each = local.collector_export_slos

  name        = "${each.key == "profiles" ? "Alloy" : "Collector"} ${each.value.display_name} export reliability"
  description = "Tracks successful ${each.value.display_name} exports from home-monitoring to Grafana Cloud."

  query {
    type = "freeform"
    freeform {
      query = <<-PROMQL
        (
          sum(rate(${each.value.sent_metric}{${each.value.selector}}[$__rate_interval]))
          /
          (
            sum(rate(${each.value.sent_metric}{${each.value.selector}}[$__rate_interval]))
            + (sum(rate({__name__=~"${each.value.failed_metrics}",${each.value.selector}}[$__rate_interval])) or vector(0))
          )
          unless
          (
            sum(rate(${each.value.sent_metric}{${each.value.selector}}[$__rate_interval]))
            + (sum(rate({__name__=~"${each.value.failed_metrics}",${each.value.selector}}[$__rate_interval])) or vector(0))
          ) == 0
        ) or vector(1)
      PROMQL
    }
  }

  objectives {
    value  = var.collector_export_slo_objective
    window = var.collector_export_slo_window
  }

  destination_datasource {
    uid = var.prometheus_datasource_uid
  }

  label {
    key   = "service"
    value = each.key == "profiles" ? "alloy" : "otel-collector"
  }

  label {
    key   = "signal"
    value = each.key
  }

  label {
    key   = "team"
    value = "homelab-operations"
  }

  alerting {
    fastburn {
      annotation {
        key   = "name"
        value = "${each.key == "profiles" ? "Alloy" : "Collector"} ${each.value.display_name} export SLO fast burn"
      }

      annotation {
        key   = "description"
        value = "${each.key == "profiles" ? "Alloy" : "Collector"} ${each.value.display_name} export failures are burning the homelab operations SLO error budget quickly."
      }

      label {
        key   = "service"
        value = each.key == "profiles" ? "alloy" : "otel-collector"
      }

      label {
        key   = "signal"
        value = each.key
      }

      label {
        key   = "team"
        value = "homelab-operations"
      }
    }

    slowburn {
      annotation {
        key   = "name"
        value = "${each.key == "profiles" ? "Alloy" : "Collector"} ${each.value.display_name} export SLO slow burn"
      }

      annotation {
        key   = "description"
        value = "${each.key == "profiles" ? "Alloy" : "Collector"} ${each.value.display_name} export failures are gradually burning the homelab operations SLO error budget."
      }

      label {
        key   = "service"
        value = each.key == "profiles" ? "alloy" : "otel-collector"
      }

      label {
        key   = "signal"
        value = each.key
      }

      label {
        key   = "team"
        value = "homelab-operations"
      }
    }
  }
}
