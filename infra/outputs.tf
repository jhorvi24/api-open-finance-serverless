output "consents_table_name" {
  description = "Name of the DynamoDB table that stores consents."
  value       = aws_dynamodb_table.consents.name
}

output "consents_table_arn" {
  description = "ARN of the DynamoDB table that stores consents."
  value       = aws_dynamodb_table.consents.arn
}

output "create_consent_function_name" {
  description = "Name of the create-consent Lambda function."
  value       = aws_lambda_function.create_consent.function_name
}

output "consent_flow_arn" {
  description = "ARN of the consent flow state machine."
  value       = aws_sfn_state_machine.consent_flow.arn
}

output "api_url" {
  description = "Base URL of the HTTP API."
  value       = aws_apigatewayv2_api.main.api_endpoint
}

output "cognito_token_endpoint" {
  description = "OAuth2 token endpoint for the client_credentials flow."
  value       = "https://${aws_cognito_user_pool_domain.main.domain}.auth.${var.aws_region}.amazoncognito.com/oauth2/token"
}

output "cognito_user_pool_id" {
  description = "Cognito user pool ID."
  value       = aws_cognito_user_pool.main.id
}

output "cognito_client_id" {
  description = "Client ID of the machine-to-machine app client."
  value       = aws_cognito_user_pool_client.machine.id
}
