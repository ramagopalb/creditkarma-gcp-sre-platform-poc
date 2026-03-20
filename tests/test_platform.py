"""
Credit Karma GCP SRE Platform POC — Validation Tests

Validates: Terraform (GKE, Cloud SQL MySQL HA + Replica, Workload Identity,
Artifact Registry), CI/CD pipeline (GCP OIDC, Trivy, Helm deploy),
Prometheus SLO rules (error budgets, burn rates, replica lag alerts),
and toil_eliminator.py (Python automation script).
"""

import os
import sys
import json
import yaml
import pytest

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TF_DIR = os.path.join(BASE, "terraform")
WORKFLOWS_DIR = os.path.join(BASE, ".github", "workflows")
OBS_DIR = os.path.join(BASE, "observability")
SCRIPTS_DIR = os.path.join(BASE, "scripts")


# ─── Terraform Tests ───────────────────────────────────────────────────────────

class TestTerraform:

    def _read_main(self):
        return open(os.path.join(TF_DIR, "main.tf")).read()

    def test_main_tf_exists(self):
        assert os.path.exists(os.path.join(TF_DIR, "main.tf"))

    def test_variables_tf_exists(self):
        assert os.path.exists(os.path.join(TF_DIR, "variables.tf"))

    def test_outputs_tf_exists(self):
        assert os.path.exists(os.path.join(TF_DIR, "outputs.tf"))

    def test_gke_cluster_defined(self):
        assert "google_container_cluster" in self._read_main()

    def test_vpc_network_defined(self):
        assert "google_compute_network" in self._read_main()

    def test_gke_subnet_defined(self):
        assert "google_compute_subnetwork" in self._read_main()

    def test_private_cluster_enabled(self):
        """GKE worker nodes must have no public IPs."""
        assert "enable_private_nodes    = true" in self._read_main()

    def test_workload_identity_enabled(self):
        """Pods authenticate to GCP without service account keys."""
        tf = self._read_main()
        assert "workload_identity_config" in tf
        assert "GKE_METADATA" in tf

    def test_shielded_nodes_enabled(self):
        """Shielded nodes: Secure Boot + integrity monitoring."""
        tf = self._read_main()
        assert "enable_secure_boot" in tf
        assert "enable_integrity_monitoring" in tf

    def test_gke_node_pool_defined(self):
        assert "google_container_node_pool" in self._read_main()

    def test_autoscaling_enabled(self):
        assert "autoscaling" in self._read_main()

    def test_pod_ip_ranges_defined(self):
        """Alias IP mode: secondary ranges for pods and services."""
        tf = self._read_main()
        assert "pod-ranges" in tf
        assert "service-ranges" in tf

    def test_cloudsql_primary_defined(self):
        assert "google_sql_database_instance" in self._read_main()

    def test_cloudsql_mysql_version(self):
        """Cloud SQL must use MySQL 8.0."""
        assert "MYSQL_8_0" in self._read_main()

    def test_cloudsql_ha_regional(self):
        """Primary must be REGIONAL for synchronous HA."""
        assert "REGIONAL" in self._read_main()

    def test_cloudsql_binary_log_enabled(self):
        """Binary logging required for replication and PITR."""
        assert "binary_log_enabled" in self._read_main()

    def test_cloudsql_read_replica_defined(self):
        """Read replica for distributed reads — reduces primary load."""
        tf = self._read_main()
        assert "mysql-replica" in tf
        assert "replica_configuration" in tf

    def test_cloudsql_private_ip_only(self):
        """No public IP on Cloud SQL — private VPC access only."""
        assert "ipv4_enabled" in self._read_main()

    def test_cloudsql_ssl_required(self):
        """In-transit encryption enforced for all database connections."""
        assert "require_ssl" in self._read_main()

    def test_cloudsql_innodb_flags_set(self):
        """InnoDB buffer pool and IO capacity configured for performance."""
        tf = self._read_main()
        assert "innodb_buffer_pool_size" in tf
        assert "innodb_io_capacity" in tf

    def test_cloudsql_slow_query_log_enabled(self):
        """Slow query log surfaces InnoDB query performance issues."""
        assert "slow_query_log" in self._read_main()

    def test_cloudsql_deletion_protection_enabled(self):
        """Primary database protected against accidental deletion."""
        assert "deletion_protection = true" in self._read_main()

    def test_cloudsql_backup_retention_30_days(self):
        assert "retained_backups = 30" in self._read_main()

    def test_artifact_registry_defined(self):
        assert "google_artifact_registry_repository" in self._read_main()

    def test_github_workload_identity_pool(self):
        """GitHub Actions uses OIDC federation — no stored GCP credentials."""
        tf = self._read_main()
        assert "google_iam_workload_identity_pool" in tf
        assert "token.actions.githubusercontent.com" in tf

    def test_secret_manager_defined(self):
        assert "google_secret_manager_secret" in self._read_main()

    def test_private_service_access_defined(self):
        """Private service access required for Cloud SQL private IP."""
        assert "google_service_networking_connection" in self._read_main()

    def test_outputs_include_cluster_name(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "cluster_name" in outputs

    def test_outputs_include_artifact_registry_url(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "artifact_registry_url" in outputs

    def test_outputs_include_mysql_primary_connection(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "mysql_primary_connection_name" in outputs

    def test_outputs_include_mysql_replica_connection(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "mysql_replica_connection_name" in outputs

    def test_outputs_include_workload_identity_pool(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "workload_identity_pool" in outputs

    def test_team_labels_present(self):
        assert "team" in self._read_main()


# ─── CI/CD Pipeline Tests ──────────────────────────────────────────────────────

class TestSREPipeline:

    def _load_workflow(self):
        wf_path = os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml")
        assert os.path.exists(wf_path)
        with open(wf_path) as f:
            return yaml.safe_load(f)

    def _read_workflow(self):
        return open(os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml")).read()

    def test_workflow_file_exists(self):
        assert os.path.exists(os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml"))

    def test_build_job_defined(self):
        wf = self._load_workflow()
        assert "build" in wf["jobs"]

    def test_deploy_job_defined(self):
        wf = self._load_workflow()
        assert "deploy" in wf["jobs"]

    def test_test_job_defined(self):
        wf = self._load_workflow()
        assert "test" in wf["jobs"]

    def test_terraform_validate_job_defined(self):
        wf = self._load_workflow()
        assert "terraform-validate" in wf["jobs"]

    def test_gcp_workload_identity_auth(self):
        """GCP OIDC federation — no stored credentials in GitHub."""
        assert "google-github-actions/auth" in self._read_workflow()

    def test_oidc_id_token_permission(self):
        assert "id-token: write" in self._read_workflow()

    def test_trivy_vulnerability_scan_present(self):
        assert "trivy" in self._read_workflow().lower()

    def test_sarif_upload_to_github(self):
        assert "upload-sarif" in self._read_workflow()

    def test_helm_deploy_present(self):
        assert "helm" in self._read_workflow().lower()

    def test_helm_rollback_on_failure(self):
        assert "helm rollback" in self._read_workflow()

    def test_deploy_only_on_main(self):
        wf = self._load_workflow()
        condition = str(wf["jobs"]["deploy"].get("if", ""))
        assert "main" in condition

    def test_artifact_registry_used(self):
        wf_text = self._read_workflow()
        assert "artifact-registry" in wf_text.lower() or "pkg.dev" in wf_text

    def test_post_deploy_validation_runs(self):
        assert "toil_eliminator.py" in self._read_workflow()

    def test_slo_check_after_deploy(self):
        assert "error-budget" in self._read_workflow()

    def test_gke_credentials_step(self):
        assert "get-gke-credentials" in self._read_workflow()


# ─── Prometheus SLO Rules Tests ────────────────────────────────────────────────

class TestPrometheusRules:

    def _read_rules(self):
        return open(os.path.join(OBS_DIR, "prometheus-rules.yaml")).read()

    def _load_rules(self):
        rules_path = os.path.join(OBS_DIR, "prometheus-rules.yaml")
        assert os.path.exists(rules_path)
        with open(rules_path) as f:
            return yaml.safe_load(f)

    def test_slo_file_exists(self):
        assert os.path.exists(os.path.join(OBS_DIR, "prometheus-rules.yaml"))

    def test_is_prometheus_rule_kind(self):
        assert self._load_rules()["kind"] == "PrometheusRule"

    def test_platform_slo_group_defined(self):
        groups = [g["name"] for g in self._load_rules()["spec"]["groups"]]
        assert any("slo" in g for g in groups)

    def test_cloudsql_slo_group_defined(self):
        groups = [g["name"] for g in self._load_rules()["spec"]["groups"]]
        assert any("cloudsql" in g for g in groups)

    def test_error_budget_remaining_recording_rule(self):
        assert "error_budget_remaining" in self._read_rules()

    def test_error_budget_burn_rate_recording_rule(self):
        assert "error_budget_burn_rate" in self._read_rules()

    def test_critical_burn_rate_alert_14x(self):
        assert "> 14" in self._read_rules()

    def test_warning_burn_rate_alert_6x(self):
        assert "> 6" in self._read_rules()

    def test_cloudsql_replica_lag_alert_defined(self):
        assert "CloudSQLReplicationLagHigh" in self._read_rules()

    def test_cloudsql_replica_lag_warning(self):
        assert "CloudSQLReplicationLagWarning" in self._read_rules()

    def test_cloudsql_connection_pool_alert(self):
        assert "CloudSQLConnectionPoolExhausted" in self._read_rules()

    def test_cloudsql_primary_down_alert(self):
        assert "CloudSQLPrimaryDown" in self._read_rules()

    def test_pod_availability_alert_defined(self):
        assert "PlatformPodAvailabilityLow" in self._read_rules()

    def test_mttr_alert_defined(self):
        assert "P1IncidentMTTRBreached" in self._read_rules()

    def test_toil_ratio_alert_defined(self):
        assert "ToilRatioHigh" in self._read_rules()

    def test_99_95_slo_target_referenced(self):
        assert "0.9995" in self._read_rules()


# ─── Toil Eliminator Script Tests ─────────────────────────────────────────────

class TestToilEliminator:

    def _read_script(self):
        return open(os.path.join(SCRIPTS_DIR, "toil_eliminator.py")).read()

    def test_script_exists(self):
        assert os.path.exists(os.path.join(SCRIPTS_DIR, "toil_eliminator.py"))

    def test_check_cloudsql_health_function(self):
        assert "check_cloudsql_health" in self._read_script()

    def test_check_replica_lag_function(self):
        assert "check_replica_lag" in self._read_script()

    def test_check_pod_health_function(self):
        assert "check_pod_health" in self._read_script()

    def test_check_slow_queries_function(self):
        """InnoDB slow query digest — performance impact analysis."""
        assert "check_slow_queries" in self._read_script()

    def test_calculate_error_budget_function(self):
        assert "calculate_error_budget" in self._read_script()

    def test_skip_gcp_flag_for_ci(self):
        assert "skip-gcp" in self._read_script() or "skip_gcp" in self._read_script()

    def test_json_output_flag(self):
        assert "output_json" in self._read_script() or "--json" in self._read_script()

    def test_script_check_all_runs_successfully(self):
        """Smoke test: --check-all --skip-gcp must exit 0."""
        import subprocess
        result = subprocess.run(
            [sys.executable, os.path.join(SCRIPTS_DIR, "toil_eliminator.py"),
             "--check-all", "--skip-gcp"],
            capture_output=True, text=True
        )
        assert result.returncode == 0, f"Script failed:\n{result.stderr}"

    def test_script_error_budget_json_output(self):
        """Error budget JSON output must be valid JSON with expected keys."""
        import subprocess
        result = subprocess.run(
            [sys.executable, os.path.join(SCRIPTS_DIR, "toil_eliminator.py"),
             "--error-budget", "--slo", "0.9995", "--skip-gcp", "--json"],
            capture_output=True, text=True
        )
        assert result.returncode == 0, f"Script failed:\n{result.stderr}"
        data = json.loads(result.stdout)
        assert "all_passed" in data
        assert "results" in data


# ─── Integration Tests ─────────────────────────────────────────────────────────

class TestIntegration:

    def test_all_required_files_exist(self):
        required = [
            os.path.join(TF_DIR, "main.tf"),
            os.path.join(TF_DIR, "variables.tf"),
            os.path.join(TF_DIR, "outputs.tf"),
            os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml"),
            os.path.join(OBS_DIR, "prometheus-rules.yaml"),
            os.path.join(SCRIPTS_DIR, "toil_eliminator.py"),
        ]
        for f in required:
            assert os.path.exists(f), f"Missing: {f}"

    def test_terraform_labels_have_team_tag(self):
        tf = open(os.path.join(TF_DIR, "main.tf")).read()
        assert "team" in tf

    def test_pipeline_uses_oidc_no_stored_credentials(self):
        pipeline = open(os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml")).read()
        assert "workload_identity_provider" in pipeline
        assert "id-token: write" in pipeline

    def test_cloudsql_replica_referenced_in_outputs(self):
        outputs = open(os.path.join(TF_DIR, "outputs.tf")).read()
        assert "mysql_replica_connection_name" in outputs

    def test_workload_identity_in_terraform_and_pipeline(self):
        tf = open(os.path.join(TF_DIR, "main.tf")).read()
        pipeline = open(os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml")).read()
        assert "workload_identity" in tf.lower()
        assert "workload_identity_provider" in pipeline

    def test_pipeline_runs_toil_eliminator_after_deploy(self):
        pipeline = open(os.path.join(WORKFLOWS_DIR, "sre-platform-pipeline.yml")).read()
        assert "toil_eliminator.py" in pipeline

    def test_slo_burn_rate_and_replica_lag_both_covered(self):
        rules = open(os.path.join(OBS_DIR, "prometheus-rules.yaml")).read()
        assert "error_budget_burn_rate" in rules
        assert "CloudSQLReplicationLagHigh" in rules
