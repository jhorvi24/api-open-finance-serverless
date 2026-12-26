locals {
  aggregation_flow_name = "${var.project_name}-${var.environment}-aggregation-flow"

  fetch_retry = [
    {
      ErrorEquals = [
        "Lambda.ServiceException",
        "Lambda.AWSLambdaException",
        "Lambda.SdkClientException",
        "Lambda.TooManyRequestsException",
        "InstitutionUnavailableError",
      ]
      IntervalSeconds = 1
      MaxAttempts     = 2
      BackoffRate     = 2
      JitterStrategy  = "FULL"
    }
  ]
}

resource "aws_cloudwatch_log_group" "aggregation_flow" {
  name              = "/aws/vendedlogs/states/${local.aggregation_flow_name}"
  retention_in_days = 14
}

resource "aws_iam_role" "aggregation_flow" {
  name               = "${local.aggregation_flow_name}-role"
  assume_role_policy = data.aws_iam_policy_document.states_assume_role.json
}

data "aws_iam_policy_document" "aggregation_flow" {
  statement {
    sid       = "InvokeFetchLambda"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.fetch_institution_data.arn]
  }

  statement {
    sid     = "QueryConsentsByUser"
    actions = ["dynamodb:Query"]
    resources = [
      aws_dynamodb_table.consents.arn,
      "${aws_dynamodb_table.consents.arn}/index/*",
    ]
  }

  statement {
    sid = "DeliverLogs"
    actions = [
      "logs:CreateLogDelivery",
      "logs:GetLogDelivery",
      "logs:UpdateLogDelivery",
      "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries",
      "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "WriteTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "aggregation_flow" {
  name   = "${local.aggregation_flow_name}-policy"
  role   = aws_iam_role.aggregation_flow.id
  policy = data.aws_iam_policy_document.aggregation_flow.json
}

resource "aws_sfn_state_machine" "aggregation_flow" {
  name     = local.aggregation_flow_name
  role_arn = aws_iam_role.aggregation_flow.arn
  type     = "EXPRESS"

  definition = jsonencode({
    Comment       = "Aggregates data from every institution the user has an approved consent with."
    QueryLanguage = "JSONata"
    StartAt       = "ValidateInput"
    States = {
      ValidateInput = {
        Type = "Choice"
        Choices = [
          {
            Condition = "{% $type($states.input.user_id) = 'string' and $length($states.input.user_id) > 0 %}"
            Next      = "GetApprovedConsents"
          },
        ]
        Default = "InvalidRequest"
      }

      InvalidRequest = {
        Type  = "Fail"
        Error = "InvalidAggregationRequest"
        Cause = "user_id is required"
      }

      GetApprovedConsents = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:dynamodb:query"
        Arguments = {
          TableName                = aws_dynamodb_table.consents.name
          IndexName                = "user_id-created_at-index"
          KeyConditionExpression   = "user_id = :u"
          FilterExpression         = "#s = :approved AND expires_at_epoch > :now"
          ExpressionAttributeNames = { "#s" = "status" }
          ExpressionAttributeValues = {
            ":u"        = { S = "{% $states.input.user_id %}" }
            ":approved" = { S = "APPROVED" }
            ":now"      = { N = "{% $string($floor($millis() / 1000)) %}" }
          }
        }
        Assign = {
          user_id  = "{% $states.input.user_id %}"
          consents = "{% [$states.result.Items.{'consent_id': consent_id.S, 'institution_id': institution_id.S, 'permissions': [permissions.L.S]}] %}"
        }
        Next = "HasConsents"
      }

      HasConsents = {
        Type = "Choice"
        Choices = [
          {
            Condition = "{% $count($consents) > 0 %}"
            Next      = "FetchInstitutions"
          },
        ]
        Default = "NoConsents"
      }

      NoConsents = {
        Type   = "Pass"
        Output = "{% {'user_id': $user_id, 'status': 'NO_CONSENT', 'total_balance': 0, 'currency': 'COP', 'institutions': []} %}"
        End    = true
      }

      FetchInstitutions = {
        Type           = "Map"
        Items          = "{% $consents %}"
        MaxConcurrency = 5
        ItemSelector = {
          user_id = "{% $user_id %}"
          consent = "{% $states.context.Map.Item.Value %}"
        }
        ItemProcessor = {
          ProcessorConfig = { Mode = "INLINE" }
          StartAt         = "FetchInstitutionData"
          States = {
            FetchInstitutionData = {
              Type     = "Task"
              Resource = "arn:aws:states:::lambda:invoke"
              Arguments = {
                FunctionName = aws_lambda_function.fetch_institution_data.arn
                Payload = {
                  user_id        = "{% $states.input.user_id %}"
                  consent_id     = "{% $states.input.consent.consent_id %}"
                  institution_id = "{% $states.input.consent.institution_id %}"
                  permissions    = "{% $states.input.consent.permissions %}"
                }
              }
              Output = "{% $states.result.Payload %}"
              Retry  = local.fetch_retry
              Catch = [
                {
                  ErrorEquals = ["States.ALL"]
                  Output      = "{% {'institution_id': $states.input.consent.institution_id, 'consent_id': $states.input.consent.consent_id, 'status': 'UNAVAILABLE', 'error': $states.errorOutput.Error} %}"
                  Next        = "InstitutionFailed"
                },
              ]
              End = true
            }

            InstitutionFailed = {
              Type = "Pass"
              End  = true
            }
          }
        }
        Assign = {
          results = "{% $states.result %}"
        }
        Next = "Consolidate"
      }

      Consolidate = {
        Type   = "Pass"
        Output = "{% {'user_id': $user_id, 'status': $count($results[status = 'OK']) = 0 ? 'UNAVAILABLE' : ($count($results[status != 'OK']) > 0 ? 'PARTIAL' : 'COMPLETE'), 'total_balance': $sum($append([0], $results[status = 'OK'].accounts.balance)), 'currency': 'COP', 'institutions': $results} %}"
        End    = true
      }
    }
  })

  logging_configuration {
    level                  = "ERROR"
    include_execution_data = false
    log_destination        = "${aws_cloudwatch_log_group.aggregation_flow.arn}:*"
  }

  tracing_configuration {
    enabled = true
  }
}
