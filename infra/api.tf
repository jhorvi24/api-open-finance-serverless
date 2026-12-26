locals {
  api_name = "${var.project_name}-${var.environment}-api"
}

resource "aws_apigatewayv2_api" "main" {
  name          = local.api_name
  protocol_type = "HTTP"
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${local.api_name}"
  retention_in_days = 14
}

# Role assumed by API Gateway to start Step Functions executions.
data "aws_iam_policy_document" "apigw_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["apigateway.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "apigw_start_execution" {
  name               = "${local.api_name}-start-execution-role"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume_role.json
}

data "aws_iam_policy_document" "apigw_start_execution" {
  statement {
    sid       = "StartConsentFlow"
    actions   = ["states:StartExecution"]
    resources = [aws_sfn_state_machine.consent_flow.arn]
  }

  statement {
    sid       = "RunAggregationFlow"
    actions   = ["states:StartSyncExecution"]
    resources = [aws_sfn_state_machine.aggregation_flow.arn]
  }
}

resource "aws_iam_role_policy" "apigw_start_execution" {
  name   = "${local.api_name}-start-execution-policy"
  role   = aws_iam_role.apigw_start_execution.id
  policy = data.aws_iam_policy_document.apigw_start_execution.json
}

# POST /consents -> Step Functions StartExecution (no Lambda in between).
resource "aws_apigatewayv2_integration" "start_consent_flow" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY"
  integration_subtype    = "StepFunctions-StartExecution"
  credentials_arn        = aws_iam_role.apigw_start_execution.arn
  payload_format_version = "1.0"

  request_parameters = {
    StateMachineArn = aws_sfn_state_machine.consent_flow.arn
    Input           = "$request.body"
    Name            = "$context.requestId"
  }

  response_parameters {
    status_code = "200"
    mappings = {
      "overwrite:statuscode" = "202"
    }
  }
}

resource "aws_apigatewayv2_authorizer" "jwt" {
  api_id           = aws_apigatewayv2_api.main.id
  name             = "cognito-jwt"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.main.id}"
    audience = [aws_cognito_user_pool_client.machine.id]
  }
}

resource "aws_apigatewayv2_route" "post_consents" {
  api_id               = aws_apigatewayv2_api.main.id
  route_key            = "POST /consents"
  target               = "integrations/${aws_apigatewayv2_integration.start_consent_flow.id}"
  authorization_type   = "JWT"
  authorizer_id        = aws_apigatewayv2_authorizer.jwt.id
  authorization_scopes = [local.scope_consents_write]
}

# POST /aggregations -> Express state machine, synchronous.
resource "aws_apigatewayv2_integration" "run_aggregation" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY"
  integration_subtype    = "StepFunctions-StartSyncExecution"
  credentials_arn        = aws_iam_role.apigw_start_execution.arn
  payload_format_version = "1.0"

  request_parameters = {
    StateMachineArn = aws_sfn_state_machine.aggregation_flow.arn
    Input           = "$request.body"
  }
}

resource "aws_apigatewayv2_route" "post_aggregations" {
  api_id               = aws_apigatewayv2_api.main.id
  route_key            = "POST /aggregations"
  target               = "integrations/${aws_apigatewayv2_integration.run_aggregation.id}"
  authorization_type   = "JWT"
  authorizer_id        = aws_apigatewayv2_authorizer.jwt.id
  authorization_scopes = [local.scope_aggregations_read]
}

# GET /consents/{consent_id} -> Lambda.
resource "aws_apigatewayv2_integration" "get_consent" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.get_consent.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_consent" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "GET /consents/{consent_id}"
  target    = "integrations/${aws_apigatewayv2_integration.get_consent.id}"

  authorization_type   = "JWT"
  authorizer_id        = aws_apigatewayv2_authorizer.jwt.id
  authorization_scopes = [local.scope_consents_read]
}

resource "aws_lambda_permission" "apigw_get_consent" {
  statement_id  = "AllowHttpApiInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.get_consent.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/*/*"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.main.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = 10
    throttling_rate_limit  = 5
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId         = "$context.requestId"
      ip                = "$context.identity.sourceIp"
      requestTime       = "$context.requestTime"
      routeKey          = "$context.routeKey"
      status            = "$context.status"
      integrationStatus = "$context.integrationStatus"
      integrationError  = "$context.integrationErrorMessage"
      responseLatency   = "$context.responseLatency"
    })
  }
}
