locals {
  functions = {
    validator = {
      name      = "${var.name_prefix}-invoice-validator"
      command   = ["src.jobs.validator.handler"]
      log_group = var.log_group_name_validator
    }
    bronze_to_silver = {
      name      = "${var.name_prefix}-invoice-bronze-to-silver"
      command   = ["src.jobs.bronze_to_silver.handler"]
      log_group = var.log_group_name_bronze_to_silver
    }
    silver_to_gold = {
      name      = "${var.name_prefix}-invoice-silver-to-gold"
      command   = ["src.jobs.silver_to_gold.handler"]
      log_group = var.log_group_name_silver_to_gold
    }
  }
}

resource "aws_sqs_queue" "dlq" {
  for_each                  = local.functions
  name                      = "${each.value.name}-dlq"
  message_retention_seconds = 1209600 # 14 days
  tags                      = var.tags
}

data "aws_iam_policy_document" "lambda_dlq" {
  for_each = local.functions

  statement {
    sid       = "SendToDLQ"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq[each.key].arn]
  }
}

resource "aws_iam_role_policy" "lambda_dlq" {
  for_each = local.functions
  name     = "${each.value.name}-dlq-access"
  role     = var.execution_role_name
  policy   = data.aws_iam_policy_document.lambda_dlq[each.key].json
}

resource "aws_lambda_function" "pipeline" {
  for_each      = local.functions
  function_name = each.value.name
  role          = var.execution_role_arn
  package_type  = "Image"
  image_uri     = "${var.ecr_repository_url}:${var.image_tag}"
  timeout       = var.timeout_seconds
  memory_size   = var.memory_mb

  image_config {
    command = each.value.command
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq[each.key].arn
  }

  environment {
    variables = {
      LOG_LEVEL = "INFO"
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = each.value.log_group
  }

  tags = var.tags
}

resource "aws_lambda_permission" "allow_s3" {
  for_each      = local.functions
  statement_id  = "AllowS3Invoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.pipeline[each.key].function_name
  principal     = "s3.amazonaws.com"
  source_arn    = var.data_bucket_arn
}

# Single notification resource per bucket — all three triggers declared here.
resource "aws_s3_bucket_notification" "data_triggers" {
  bucket = var.data_bucket_name

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["validator"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "landing/incoming/"
  }

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["bronze_to_silver"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "bronze/invoices/"
    filter_suffix       = ".parquet"
  }

  lambda_function {
    lambda_function_arn = aws_lambda_function.pipeline["silver_to_gold"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "silver/invoices/"
    filter_suffix       = ".parquet"
  }

  depends_on = [
    aws_lambda_permission.allow_s3["validator"],
    aws_lambda_permission.allow_s3["bronze_to_silver"],
    aws_lambda_permission.allow_s3["silver_to_gold"],
  ]
}
