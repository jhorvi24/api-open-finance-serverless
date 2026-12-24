locals {
  get_consent_name = "${var.project_name}-${var.environment}-get-consent"
}

data "archive_file" "get_consent" {
  type        = "zip"
  source_dir  = "${path.module}/../src/get_consent"
  output_path = "${path.module}/../build/get_consent.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "get_consent" {
  name              = "/aws/lambda/${local.get_consent_name}"
  retention_in_days = 14
}

resource "aws_iam_role" "get_consent" {
  name               = "${local.get_consent_name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "get_consent" {
  statement {
    sid       = "ReadConsents"
    actions   = ["dynamodb:GetItem"]
    resources = [aws_dynamodb_table.consents.arn]
  }

  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.get_consent.arn}:*"]
  }

  statement {
    sid       = "WriteTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "get_consent" {
  name   = "${local.get_consent_name}-policy"
  role   = aws_iam_role.get_consent.id
  policy = data.aws_iam_policy_document.get_consent.json
}

resource "aws_lambda_function" "get_consent" {
  function_name = local.get_consent_name
  role          = aws_iam_role.get_consent.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "handler.handler"
  timeout       = 10
  memory_size   = 128

  filename         = data.archive_file.get_consent.output_path
  source_code_hash = data.archive_file.get_consent.output_base64sha256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.consents.name
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.get_consent]
}
