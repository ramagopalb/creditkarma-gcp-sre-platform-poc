output "cluster_name" {
  description = "GKE cluster name"
  value       = google_container_cluster.sre_cluster.name
}

output "cluster_endpoint" {
  description = "GKE cluster API endpoint"
  value       = google_container_cluster.sre_cluster.endpoint
  sensitive   = true
}

output "artifact_registry_url" {
  description = "Artifact Registry repository URL"
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.sre_containers.repository_id}"
}

output "mysql_primary_connection_name" {
  description = "Cloud SQL primary instance connection name (for Cloud SQL Proxy)"
  value       = google_sql_database_instance.mysql_primary.connection_name
}

output "mysql_replica_connection_name" {
  description = "Cloud SQL read replica connection name"
  value       = google_sql_database_instance.mysql_replica.connection_name
}

output "mysql_primary_private_ip" {
  description = "Cloud SQL primary private IP address"
  value       = google_sql_database_instance.mysql_primary.private_ip_address
  sensitive   = true
}

output "workload_identity_pool" {
  description = "Workload Identity Pool resource name (for GitHub Actions auth)"
  value       = google_iam_workload_identity_pool.github_pool.name
}

output "workload_identity_provider" {
  description = "Workload Identity Provider resource name"
  value       = google_iam_workload_identity_pool_provider.github_provider.name
}

output "github_actions_sa_email" {
  description = "GitHub Actions service account email"
  value       = google_service_account.github_actions.email
}

output "sre_automation_sa_email" {
  description = "SRE automation service account email"
  value       = google_service_account.sre_automation.email
}

output "vpc_name" {
  description = "VPC network name"
  value       = google_compute_network.platform_vpc.name
}

output "gke_node_pool_name" {
  description = "GKE SRE node pool name"
  value       = google_container_node_pool.sre_node_pool.name
}
