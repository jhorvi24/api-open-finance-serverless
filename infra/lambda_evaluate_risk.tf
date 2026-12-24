locals {
  evaluate_risk_name = "${var.project_name}-${var.environment}-evaluate-risk"
}

data "archive_file" "evaluate_risk" {
  type        = "zip"
  source_dir  = "${path.module}/../src/evaluate_risk"
  output_path = "${path.module}/../build/evaluate_risk.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "evaluate_risk" {
  name              = "/aws/lambda/${local.evaluate_risk_name}"
  retention_in_days = 14
}

resource "aws_iam_role" "evaluate_risk" {
  name               = "${local.evaluate_risk_name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "evaluate_risk" {
  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.evaluate_risk.arn}:*"]
  }

  statement {
    sid       = "WriteTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "evaluate_risk" {
  name   = "${local.evaluate_risk_name}-policy"
  role   = aws_iam_role.evaluate_risk.id
  policy = data.aws_iam_policy_document.evaluate_risk.json
}

resource "aws_lambda_function" "evaluate_risk" {
  function_name = local.evaluate_risk_name
  role          = aws_iam_role.evaluate_risk.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "handler.handler"
  timeout       = 10
  memory_size   = 128

  filename         = data.archive_file.evaluate_risk.output_path
  source_code_hash = data.archive_file.evaluate_risk.output_base64sha256

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.evaluate_risk]
}
