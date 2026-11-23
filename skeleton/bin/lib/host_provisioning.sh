# shellcheck shell=bash
# Pure helpers for bin/provision_deploy_hosts (no SSH, no secret writes) so they can be
# unit-tested locally by bin/test_deploy_scripts. Requires bin/lib/common.sh.

HOST_PROVISION_VERSION="${HOST_PROVISION_VERSION:-1}"

host_provision_marker() {
    echo "${HOST_CONFIG_DIR:-/etc/app}/host-provision-version"
}

# Unique, trimmed hosts from comma/space/newline separated arguments (order preserved).
dedupe_hosts() {
    printf '%s\n' "$@" | tr ', ' '\n\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | awk 'NF && !seen[$0]++'
}

_host_in_list() {
    split_hosts "${2:-}" | grep -Fxq "$1"
}

# Comma-separated role label for a host, from the exported host variables.
host_roles_csv() {
    local host="$1" roles="" role var
    for role in $(api_roles); do
        var="$(api_role_hosts_var "$role")"
        if _host_in_list "$host" "${!var:-}"; then
            if [ "$role" = "web" ]; then role="api"; fi
            case ",$roles," in *",$role,"*) ;; *) roles="${roles:+$roles,}$role" ;; esac
        fi
    done
    if _host_in_list "$host" "${FRONTEND_WEB_HOSTS:-}"; then roles="${roles:+$roles,}frontend"; fi
    if _host_in_list "$host" "${API_POSTGRES_HOST:-}" || _host_in_list "$host" "${API_REDIS_HOST:-}"; then
        roles="${roles:+$roles,}accessory"
    fi
    echo "${roles:-unknown}"
}

# Host-level Alloy: Linux node metrics only. It does not bind OTLP ports, so it never
# collides with an application-level OpenTelemetry collector.
render_host_alloy_config() {
    cat <<'ALLOY'
prometheus.exporter.unix "node" {
  disable_collectors = ["ipvs", "btrfs", "infiniband", "xfs", "zfs"]

  filesystem {
    fs_types_exclude     = "^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|tmpfs|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|rpc_pipefs|securityfs|selinuxfs|squashfs|sysfs|tracefs)$"
    mount_points_exclude = "^/(dev|proc|sys|run/credentials/.+|var/lib/docker/.+)($|/)"
    mount_timeout        = "5s"
  }
}

prometheus.relabel "host" {
  forward_to = [prometheus.remote_write.grafana.receiver]

  rule {
    target_label = "environment"
    replacement  = sys.env("HOST_METRICS_ENVIRONMENT")
  }

  rule {
    target_label = "role"
    replacement  = sys.env("HOST_METRICS_ROLE")
  }

  rule {
    target_label = "app"
    replacement  = sys.env("HOST_METRICS_APP")
  }
}

prometheus.scrape "node" {
  targets    = prometheus.exporter.unix.node.targets
  forward_to = [prometheus.relabel.host.receiver]
}

prometheus.remote_write "grafana" {
  endpoint {
    url = sys.env("GRAFANA_CLOUD_PROM_REMOTE_WRITE_URL")

    basic_auth {
      username = sys.env("GRAFANA_CLOUD_PROM_REMOTE_WRITE_USERNAME")
      password = sys.env("GRAFANA_CLOUD_PROM_REMOTE_WRITE_PASSWORD")
    }
  }
}
ALLOY
}

metrics_credentials_present() {
    [ -n "${GRAFANA_CLOUD_PROM_REMOTE_WRITE_URL:-}" ] &&
        [ -n "${GRAFANA_CLOUD_PROM_REMOTE_WRITE_USERNAME:-}" ] &&
        [ -n "${GRAFANA_CLOUD_PROM_REMOTE_WRITE_PASSWORD:-}" ]
}

journald_dropin_body() {
    cat <<'EOF'
[Journal]
SystemMaxUse=200M
SystemMaxFileSec=7day
EOF
}
