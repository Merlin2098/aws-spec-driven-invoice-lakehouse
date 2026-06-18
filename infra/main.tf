data "aws_caller_identity" "current" {}

locals {
  name_prefix = lower(replace("${var.project_name}-${var.environment}", "_", "-"))

  common_tags = merge(
    var.tags,
    {
      Project     = var.project_name
      Environment = var.environment
      Owner       = var.owner
      ManagedBy   = "Terraform"
      CostCenter  = var.cost_center
    }
  )
}

# ---------------------------------------------------------------------------
# Budget and SNS alerts
# ---------------------------------------------------------------------------

resource "aws_sns_topic" "budget_alerts" {
  count = var.budget_alert_email != "" ? 1 : 0
  name  = "${local.name_prefix}-budget-alerts"
  tags  = local.common_tags
}

resource "aws_sns_topic_subscription" "budget_email" {
  count     = var.budget_alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.budget_alerts[0].arn
  protocol  = "email"
  endpoint  = var.budget_alert_email
}

resource "aws_budgets_budget" "monthly" {
  name              = "${local.name_prefix}-monthly-budget"
  budget_type       = "COST"
  limit_amount      = tostring(var.budget_limit_usd)
  limit_unit        = "USD"
  time_unit         = "MONTHLY"
  time_period_start = "2024-01-01_00:00"

  cost_filter {
    name   = "TagKeyValue"
    values = ["user:Project$${var.project_name}"]
  }

  dynamic "notification" {
    for_each = var.budget_alert_email != "" ? [1] : []
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = 80
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.budget_alert_email]
    }
  }

  dynamic "notification" {
    for_each = var.budget_alert_email != "" ? [1] : []
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = 100
      threshold_type             = "PERCENTAGE"
      notification_type          = "FORECASTED"
      subscriber_email_addresses = [var.budget_alert_email]
    }
  }
}

# ---------------------------------------------------------------------------
# Lakehouse modules
# ---------------------------------------------------------------------------

module "s3" {
  source      = "./s3"
  name_prefix = local.name_prefix
  account_id  = data.aws_caller_identity.current.account_id
  tags        = local.common_tags
}

module "monitoring" {
  source             = "./monitoring"
  name_prefix        = local.name_prefix
  log_retention_days = var.log_retention_days
  tags               = local.common_tags
}

module "iam" {
  source             = "./iam"
  name_prefix        = local.name_prefix
  data_bucket_arn    = module.s3.data_bucket_arn
  ecr_repository_arn = module.ecr.repository_arn
  tags               = local.common_tags

  depends_on = [module.ecr]
}

module "ecr" {
  source      = "./ecr"
  name_prefix = local.name_prefix
  tags        = local.common_tags
}

module "lambda" {
  source                          = "./lambda"
  name_prefix                     = local.name_prefix
  execution_role_arn              = module.iam.lambda_execution_role_arn
  execution_role_name             = module.iam.lambda_execution_role_name
  ecr_repository_url              = module.ecr.repository_url
  image_tag                       = var.image_tag
  timeout_seconds                 = var.lambda_timeout_seconds
  memory_mb                       = var.lambda_memory_mb
  data_bucket_name                = module.s3.data_bucket_name
  data_bucket_arn                 = module.s3.data_bucket_arn
  log_group_name_validator        = module.monitoring.log_group_name_validator
  log_group_name_bronze_to_silver = module.monitoring.log_group_name_bronze_to_silver
  log_group_name_silver_to_gold   = module.monitoring.log_group_name_silver_to_gold
  tags                            = local.common_tags

  depends_on = [module.monitoring, module.ecr]
}

module "glue" {
  source           = "./glue"
  name_prefix      = local.name_prefix
  data_bucket_name = module.s3.data_bucket_name
  tags             = local.common_tags
}

module "athena" {
  source                         = "./athena"
  name_prefix                    = local.name_prefix
  athena_results_bucket_name     = module.s3.athena_results_bucket_name
  bytes_scanned_cutoff_per_query = var.athena_bytes_scanned_cutoff
  tags                           = local.common_tags
}
