###############################################################################
# Credit Karma GCP SRE Platform POC — Terraform
# Demonstrates: GKE (private cluster), Cloud SQL MySQL (HA + replication),
#               Workload Identity, Prometheus/Grafana observability, SLO
#               engineering, Python-based toil elimination automation.
###############################################################################

terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# ─── VPC ──────────────────────────────────────────────────────────────────────

resource "google_compute_network" "platform_vpc" {
  name                    = "${var.env}-creditkarma-vpc"
  auto_create_subnetworks = false

  description = "Dedicated VPC for Credit Karma SRE platform — no default routes"
}

resource "google_compute_subnetwork" "gke_subnet" {
  name          = "${var.env}-gke-subnet"
  ip_cidr_range = "10.10.0.0/20"
  region        = var.region
  network       = google_compute_network.platform_vpc.id

  secondary_ip_range {
    range_name    = "pod-ranges"
    ip_cidr_range = "10.20.0.0/16"
  }

  secondary_ip_range {
    range_name    = "service-ranges"
    ip_cidr_range = "10.30.0.0/20"
  }

  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_subnetwork" "cloudsql_subnet" {
  name                     = "${var.env}-cloudsql-subnet"
  ip_cidr_range            = "10.40.0.0/24"
  region                   = var.region
  network                  = google_compute_network.platform_vpc.id
  private_ip_google_access = true

  description = "Private subnet for Cloud SQL private service access"
}

# ─── Private Service Access (Cloud SQL) ───────────────────────────────────────

resource "google_compute_global_address" "private_ip_range" {
  name          = "${var.env}-private-ip-range"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  prefix_length = 16
  network       = google_compute_network.platform_vpc.id
}

resource "google_service_networking_connection" "private_vpc_connection" {
  network                 = google_compute_network.platform_vpc.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.private_ip_range.name]
}

# ─── GKE Cluster ──────────────────────────────────────────────────────────────

resource "google_container_cluster" "sre_cluster" {
  name     = "${var.env}-creditkarma-sre-cluster"
  location = var.zone

  network    = google_compute_network.platform_vpc.id
  subnetwork = google_compute_subnetwork.gke_subnet.id

  # Remove default node pool — use separately managed pools
  remove_default_node_pool = true
  initial_node_count       = 1

  # Private cluster — worker nodes have no public IPs
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = "172.16.0.0/28"
  }

  ip_allocation_policy {
    cluster_secondary_range_name  = "pod-ranges"
    services_secondary_range_name = "service-ranges"
  }

  # Workload Identity — pods authenticate to GCP without service account keys
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # Cluster-level logging and monitoring
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"]
  }

  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"]
    managed_prometheus {
      enabled = true
    }
  }

  addons_config {
    horizontal_pod_autoscaling {
      disabled = false
    }
    gcp_filestore_csi_driver_config {
      enabled = true
    }
  }

  maintenance_policy {
    recurring_window {
      start_time = "2024-01-01T02:00:00Z"
      end_time   = "2024-01-01T06:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  labels = {
    env     = var.env
    team    = "sre-platform"
    service = "creditkarma-sre"
    managed = "terraform"
  }
}

# ─── SRE Node Pool ────────────────────────────────────────────────────────────

resource "google_container_node_pool" "sre_node_pool" {
  name       = "${var.env}-sre-node-pool"
  cluster    = google_container_cluster.sre_cluster.id
  node_count = 2

  autoscaling {
    min_node_count = 2
    max_node_count = 10
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    machine_type = "n2-standard-4"
    disk_size_gb = 100
    disk_type    = "pd-ssd"
    image_type   = "COS_CONTAINERD"

    # Workload Identity per node
    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    # Shielded nodes — Secure Boot + integrity monitoring
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    oauth_scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
    ]

    labels = {
      env  = var.env
      role = "sre-platform"
      team = "sre"
    }

    tags = ["creditkarma-sre", "private-node"]
  }
}

# ─── Cloud SQL MySQL (Primary — HA) ───────────────────────────────────────────

resource "google_sql_database_instance" "mysql_primary" {
  name             = "${var.env}-creditkarma-mysql-primary"
  database_version = "MYSQL_8_0"
  region           = var.region

  deletion_protection = true

  settings {
    tier              = "db-n1-standard-4"
    availability_type = "REGIONAL"  # HA — synchronous replication across zones
    disk_size         = 100
    disk_type         = "PD_SSD"
    disk_autoresize   = true

    # InnoDB-aware slow query capture — performance impact analysis
    database_flags {
      name  = "slow_query_log"
      value = "on"
    }
    database_flags {
      name  = "long_query_time"
      value = "1"
    }
    database_flags {
      name  = "innodb_buffer_pool_size"
      value = "4294967296"  # 4 GB
    }
    database_flags {
      name  = "innodb_io_capacity"
      value = "2000"
    }
    database_flags {
      name  = "general_log"
      value = "off"
    }
    database_flags {
      name  = "log_output"
      value = "FILE"
    }

    backup_configuration {
      enabled                        = true
      binary_log_enabled             = true  # Required for replication + PITR
      start_time                     = "03:00"
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = 30
        retention_unit   = "COUNT"
      }
    }

    ip_configuration {
      ipv4_enabled                                  = false  # Private IP only
      private_network                               = google_compute_network.platform_vpc.id
      enable_private_path_for_google_cloud_services = true
      require_ssl                                   = true
    }

    maintenance_window {
      day  = 7  # Sunday
      hour = 2
      update_track = "stable"
    }

    insights_config {
      query_insights_enabled  = true
      query_string_length     = 1024
      record_application_tags = true
      record_client_address   = false
    }

    labels = {
      env     = var.env
      role    = "mysql-primary"
      team    = "sre-platform"
      managed = "terraform"
    }
  }

  depends_on = [google_service_networking_connection.private_vpc_connection]
}

# ─── Cloud SQL MySQL (Read Replica — distributed reads) ───────────────────────

resource "google_sql_database_instance" "mysql_replica" {
  name                 = "${var.env}-creditkarma-mysql-replica"
  database_version     = "MYSQL_8_0"
  region               = var.region
  master_instance_name = google_sql_database_instance.mysql_primary.name

  deletion_protection = false

  replica_configuration {
    failover_target = false  # Read replica (not HA failover)
  }

  settings {
    tier      = "db-n1-standard-2"
    disk_size = 100
    disk_type = "PD_SSD"

    database_flags {
      name  = "innodb_buffer_pool_size"
      value = "2147483648"  # 2 GB
    }

    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.platform_vpc.id
      require_ssl     = true
    }

    labels = {
      env     = var.env
      role    = "mysql-replica"
      team    = "sre-platform"
      managed = "terraform"
    }
  }

  depends_on = [google_sql_database_instance.mysql_primary]
}

# ─── Cloud SQL Database & User ────────────────────────────────────────────────

resource "google_sql_database" "platform_db" {
  name     = "creditkarma_platform"
  instance = google_sql_database_instance.mysql_primary.name
  charset  = "utf8mb4"
  collation = "utf8mb4_unicode_ci"
}

resource "google_sql_user" "platform_user" {
  name     = "platform_svc"
  instance = google_sql_database_instance.mysql_primary.name
  password = var.db_password

  deletion_policy = "ABANDON"
}

# ─── Artifact Registry ────────────────────────────────────────────────────────

resource "google_artifact_registry_repository" "sre_containers" {
  location      = var.region
  repository_id = "${var.env}-creditkarma-sre-containers"
  description   = "Container images for Credit Karma SRE platform"
  format        = "DOCKER"

  labels = {
    env     = var.env
    team    = "sre-platform"
    managed = "terraform"
  }
}

# ─── Workload Identity for GitHub Actions ─────────────────────────────────────

resource "google_iam_workload_identity_pool" "github_pool" {
  workload_identity_pool_id = "${var.env}-github-pool"
  display_name              = "GitHub Actions Identity Pool"
  description               = "OIDC federation — no stored GCP credentials in GitHub"
  disabled                  = false
}

resource "google_iam_workload_identity_pool_provider" "github_provider" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github_pool.workload_identity_pool_id
  workload_identity_pool_provider_id = "${var.env}-github-provider"
  display_name                       = "GitHub OIDC Provider"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.actor"      = "assertion.actor"
    "attribute.repository" = "assertion.repository"
  }

  attribute_condition = "assertion.repository_owner == '${var.github_org}'"
}

# ─── Service Accounts ─────────────────────────────────────────────────────────

resource "google_service_account" "sre_automation" {
  account_id   = "${var.env}-sre-automation"
  display_name = "SRE Automation Service Account"
  description  = "Used by Python toil-elimination scripts and runbooks"
}

resource "google_service_account" "github_actions" {
  account_id   = "${var.env}-github-actions"
  display_name = "GitHub Actions SA"
  description  = "Federated — no keys stored, authenticates via OIDC"
}

# ─── Secret Manager ───────────────────────────────────────────────────────────

resource "google_secret_manager_secret" "db_password" {
  secret_id = "${var.env}-creditkarma-db-password"

  replication {
    auto {}
  }

  labels = {
    env     = var.env
    team    = "sre-platform"
    managed = "terraform"
  }
}

resource "google_secret_manager_secret" "db_connection_string" {
  secret_id = "${var.env}-creditkarma-db-connection"

  replication {
    auto {}
  }

  labels = {
    env     = var.env
    team    = "sre-platform"
    managed = "terraform"
  }
}

# ─── IAM Bindings ─────────────────────────────────────────────────────────────

resource "google_project_iam_member" "sre_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.sre_automation.email}"
}

resource "google_project_iam_member" "sre_monitoring_viewer" {
  project = var.project_id
  role    = "roles/monitoring.viewer"
  member  = "serviceAccount:${google_service_account.sre_automation.email}"
}

resource "google_project_iam_member" "github_ar_writer" {
  project = var.project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${google_service_account.github_actions.email}"
}

resource "google_service_account_iam_member" "github_workload_identity" {
  service_account_id = google_service_account.github_actions.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github_pool.name}/attribute.repository/${var.github_org}/${var.github_repo}"
}
