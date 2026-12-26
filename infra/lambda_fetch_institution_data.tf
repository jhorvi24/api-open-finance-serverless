locals {
  fetch_institution_data_name = "${var.project_name}-${var.environment}-fetch-institution-data"
}

data "archive_file" "fetch_institution_data" {
  type        = "zip"
  source_dir  = "${path.module}/../src/fetch_institution_data"
  output_path = "${path.module}/../build/fetch_institution_data.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "fetch_institution_data" {
  name              = "/aws/lambda/${local.fetch_institution_data_name}"
  retention_in_days = 14
}

resource "aws_iam_role" "fetch_institution_data" {
  name               = "${local.fetch_institution_data_name}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "fetch_institution_data" {
  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.fetch_institution_data.arn}:*"]
  }

  statement {
    sid       = "WriteTraces"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "fetch_institution_data" {
  name   = "${local.fetch_institution_data_name}-policy"
  role   = aws_iam_role.fetch_institution_data.id
  policy = data.aws_iam_policy_document.fetch_institution_data.json
}

resource "aws_lambda_function" "fetch_institution_data" {
  function_name = local.fetch_institution_data_name
  role          = aws_iam_role.fetch_institution_data.arn
  runtime       = "python3.12"
  architectures = ["arm64"]
  handler       = "handler.handler"
  timeout       = 10
  memory_size   = 128

  filename         = data.archive_file.fetch_institution_data.output_path
  source_code_hash = data.archive_file.fetch_institution_data.output_base64sha256

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.fetch_institution_data]
}
