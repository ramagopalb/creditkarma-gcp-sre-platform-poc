variable "project_id" {
  description = "GCP project ID"
  type        = string
}

variable "region" {
  description = "GCP region"
  type        = string
  default     = "europe-west2"
}

variable "zone" {
  description = "GCP zone for zonal resources (GKE)"
  type        = string
  default     = "europe-west2-a"
}

variable "env" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "db_password" {
  description = "Cloud SQL MySQL platform user password"
  type        = string
  sensitive   = true
}

variable "github_org" {
  description = "GitHub organisation (for Workload Identity attribute condition)"
  type        = string
  default     = "ramagopalb"
}

variable "github_repo" {
  description = "GitHub repository name for OIDC federation"
  type        = string
  default     = "creditkarma-gcp-sre-platform-poc"
}
