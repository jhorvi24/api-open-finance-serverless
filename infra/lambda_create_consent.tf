locals {
  create_consent_name = "${var.project_name}-${var.environment}-create-consent"
}

data "archive_file" "create_consent" {
  type        = "zip"
  source_dir  = "${path.module}/../src/create_consent"
  output_path = "${path.module}/../build/create_consent.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "create_consent" {
  name              = "/aws/lambda/${local.create_consent_name}"
  retention_in_days = 14
}

data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "create_consent" {
  name               = "${local.create_consent_name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "create_consent" {
  statement {
    sid       = "WriteConsents"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.consents.arn]
  }

  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.create_consent.arn}:*"]
  }

  statement {
    sid       = "WriteTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "create_consent" {
  name   = "${local.create_consent_name}-policy"
  role   = aws_iam_role.create_consent.id
  policy = data.aws_iam_policy_document.create_consent.json
}

resource "aws_lambda_function" "create_consent" {
  function_name = local.create_consent_name
  role          = aws_iam_role.create_consent.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "handler.handler"
  timeout       = 10
  memory_size   = 128

  filename         = data.archive_file.create_consent.output_path
  source_code_hash = data.archive_file.create_consent.output_base64sha256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.consents.name
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.create_consent]
}
