resource "grafana_folder" "homelab_operations_alerts" {
  title = "Homelab Operations"
}

resource "grafana_contact_point" "homelab_operations_irm" {
  name = "Homelab Operations IRM"

  oncall {
    url = grafana_oncall_integration.homelab_operations.link
  }
}

resource "grafana_notification_policy" "default" {
  contact_point = "grafana-default-email"
  group_by      = ["grafana_folder", "alertname"]

  policy {
    matcher {
      label = "team"
      match = "="
      value = "homelab-operations"
    }

    contact_point = grafana_contact_point.homelab_operations_irm.name
    group_by      = ["grafana_folder", "alertname"]
  }
}
