locals {
  function_names = {
    validator        = "${var.name_prefix}-invoice-validator"
    bronze_to_silver = "${var.name_prefix}-invoice-bronze-to-silver"
    silver_to_gold   = "${var.name_prefix}-invoice-silver-to-gold"
  }
}

resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.function_names
  name              = "/aws/lambda/${each.value}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  for_each            = local.function_names
  alarm_name          = "${var.name_prefix}-${each.key}-errors"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = var.alarm_evaluation_periods
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = var.alarm_period_seconds
  statistic           = "Sum"
  threshold           = var.alarm_error_threshold
  alarm_description   = "Invoice pipeline Lambda ${each.value} errors exceeded threshold."
  treat_missing_data  = "notBreaching"

  dimensions = {
    FunctionName = each.value
  }

  tags = var.tags
}
