locals {
  state_machine_name = "${var.project_name}-${var.environment}-consent-flow"

  lambda_retry = [
    {
      ErrorEquals = [
        "Lambda.ServiceException",
        "Lambda.AWSLambdaException",
        "Lambda.SdkClientException",
        "Lambda.TooManyRequestsException",
      ]
      IntervalSeconds = 2
      MaxAttempts     = 3
      BackoffRate     = 2
      JitterStrategy  = "FULL"
    }
  ]

  # Direct DynamoDB integration: updates the consent status without a Lambda.
  update_status_state = {
    for outcome in ["APPROVED", "REJECTED"] : outcome => {
      Type     = "Task"
      Resource = "arn:aws:states:::dynamodb:updateItem"
      Arguments = {
        TableName           = aws_dynamodb_table.consents.name
        Key                 = { consent_id = { S = "{% $consent.consent_id %}" } }
        ConditionExpression = "attribute_exists(consent_id)"
        UpdateExpression    = "SET #s = :s, updated_at = :t, risk_score = :r, risk_reasons = :reasons"
        ExpressionAttributeNames = {
          "#s" = "status"
        }
        ExpressionAttributeValues = {
          ":s"       = { S = outcome }
          ":t"       = { S = "{% $now() %}" }
          ":r"       = { N = "{% $string($risk.score) %}" }
          ":reasons" = { L = "{% [$risk.reasons.{'S': $}] %}" }
        }
      }
      Output = "{% {'consent_id': $consent.consent_id, 'status': '${outcome}', 'reasons': $risk.reasons} %}"
      End    = true
    }
  }
}

resource "aws_cloudwatch_log_group" "state_machine" {
  name              = "/aws/vendedlogs/states/${local.state_machine_name}"
  retention_in_days = 14
}

data "aws_iam_policy_document" "states_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "state_machine" {
  name               = "${local.state_machine_name}-role"
  assume_role_policy = data.aws_iam_policy_document.states_assume_role.json
}

data "aws_iam_policy_document" "state_machine" {
  statement {
    sid     = "InvokeLambdas"
    actions = ["lambda:InvokeFunction"]
    resources = [
      aws_lambda_function.create_consent.arn,
      aws_lambda_function.evaluate_risk.arn,
    ]
  }

  statement {
    sid       = "UpdateConsents"
    actions   = ["dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.consents.arn]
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

resource "aws_iam_role_policy" "state_machine" {
  name   = "${local.state_machine_name}-policy"
  role   = aws_iam_role.state_machine.id
  policy = data.aws_iam_policy_document.state_machine.json
}

resource "aws_sfn_state_machine" "consent_flow" {
  name     = local.state_machine_name
  role_arn = aws_iam_role.state_machine.arn
  type     = "STANDARD"

  definition = jsonencode({
    Comment       = "Consent lifecycle: create, evaluate risk, approve or reject."
    QueryLanguage = "JSONata"
    StartAt       = "CreateConsent"
    States = merge(
      {
        CreateConsent = {
          Type     = "Task"
          Resource = "arn:aws:states:::lambda:invoke"
          Arguments = {
            FunctionName = aws_lambda_function.create_consent.arn
            Payload      = "{% $merge([$states.input, {'consent_id': $states.context.Execution.Name}]) %}"
          }
          Assign = {
            request = "{% $states.input %}"
            consent = "{% $states.result.Payload %}"
          }
          Retry = local.lambda_retry
          Catch = [
            {
              ErrorEquals = ["ValidationError"]
              Next        = "InvalidRequest"
            },
            {
              ErrorEquals = ["States.ALL"]
              Next        = "ConsentCreationFailed"
            },
          ]
          Next = "EvaluateRisk"
        }

        InvalidRequest = {
          Type  = "Fail"
          Error = "InvalidConsentRequest"
          Cause = "{% $states.input.Cause %}"
        }

        ConsentCreationFailed = {
          Type  = "Fail"
          Error = "ConsentCreationFailed"
          Cause = "{% $states.input.Cause %}"
        }

        EvaluateRisk = {
          Type     = "Task"
          Resource = "arn:aws:states:::lambda:invoke"
          Arguments = {
            FunctionName = aws_lambda_function.evaluate_risk.arn
            Payload = {
              consent_id     = "{% $consent.consent_id %}"
              user_id        = "{% $request.user_id %}"
              institution_id = "{% $request.institution_id %}"
              permissions    = "{% $request.permissions %}"
            }
          }
          Assign = {
            risk = "{% $states.result.Payload %}"
          }
          Retry = local.lambda_retry
          Catch = [
            {
              ErrorEquals = ["States.ALL"]
              Next        = "MarkConsentError"
            },
          ]
          Next = "DecideOutcome"
        }

        DecideOutcome = {
          Type = "Choice"
          Choices = [
            {
              Condition = "{% $risk.decision = 'APPROVED' %}"
              Next      = "ApproveConsent"
            },
          ]
          Default = "RejectConsent"
        }

        MarkConsentError = {
          Type     = "Task"
          Resource = "arn:aws:states:::dynamodb:updateItem"
          Arguments = {
            TableName        = aws_dynamodb_table.consents.name
            Key              = { consent_id = { S = "{% $consent.consent_id %}" } }
            UpdateExpression = "SET #s = :s, updated_at = :t"
            ExpressionAttributeNames = {
              "#s" = "status"
            }
            ExpressionAttributeValues = {
              ":s" = { S = "ERROR" }
              ":t" = { S = "{% $now() %}" }
            }
          }
          Next = "RiskEvaluationFailed"
        }

        RiskEvaluationFailed = {
          Type  = "Fail"
          Error = "RiskEvaluationFailed"
          Cause = "Risk evaluation failed; consent marked as ERROR."
        }
      },
      {
        ApproveConsent = local.update_status_state["APPROVED"]
        RejectConsent  = local.update_status_state["REJECTED"]
      },
    )
  })

  logging_configuration {
    level                  = "ERROR"
    include_execution_data = false
    log_destination        = "${aws_cloudwatch_log_group.state_machine.arn}:*"
  }

  tracing_configuration {
    enabled = true
  }
}
