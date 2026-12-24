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
