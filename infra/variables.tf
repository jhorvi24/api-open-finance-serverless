variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project name used as prefix for resource names."
  type        = string
  default     = "open-finance"
}

variable "environment" {
  description = "Deployment environment (for example dev, prod)."
  type        = string
  default     = "dev"
}
