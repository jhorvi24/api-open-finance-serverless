locals {
  resource_server_id = "open-finance"

  scope_consents_read     = "${local.resource_server_id}/consents.read"
  scope_consents_write    = "${local.resource_server_id}/consents.write"
  scope_aggregations_read = "${local.resource_server_id}/aggregations.read"
}

resource "aws_cognito_user_pool" "main" {
  name = "${var.project_name}-${var.environment}-pool"
}

resource "aws_cognito_user_pool_domain" "main" {
  domain       = "${var.project_name}-${var.environment}-${data.aws_caller_identity.current.account_id}"
  user_pool_id = aws_cognito_user_pool.main.id
}

resource "aws_cognito_resource_server" "api" {
  identifier   = local.resource_server_id
  name         = "Open Finance API"
  user_pool_id = aws_cognito_user_pool.main.id

  scope {
    scope_name        = "consents.read"
    scope_description = "Read consents"
  }

  scope {
    scope_name        = "consents.write"
    scope_description = "Create consents"
  }

  scope {
    scope_name        = "aggregations.read"
    scope_description = "Read aggregated financial data"
  }
}

resource "aws_cognito_user_pool_client" "machine" {
  name         = "${var.project_name}-${var.environment}-machine-client"
  user_pool_id = aws_cognito_user_pool.main.id

  generate_secret                      = true
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["client_credentials"]
  allowed_oauth_scopes = [
    local.scope_consents_read,
    local.scope_consents_write,
    local.scope_aggregations_read,
  ]
  supported_identity_providers = ["COGNITO"]

  access_token_validity = 60

  token_validity_units {
    access_token = "minutes"
  }

  depends_on = [aws_cognito_resource_server.api]
}
