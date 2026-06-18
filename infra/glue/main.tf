resource "aws_glue_catalog_database" "invoices" {
  name = "invoices_db"
}

resource "aws_glue_catalog_table" "landing_invoices" {
  name          = "landing_invoices"
  database_name = aws_glue_catalog_database.invoices.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "EXTERNAL"               = "TRUE"
    "skip.header.line.count" = "1"
  }

  storage_descriptor {
    location      = "s3://${var.data_bucket_name}/landing/incoming/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.serde2.OpenCSVSerde"
      parameters = {
        "separatorChar" = ","
        "quoteChar"     = "\""
        "escapeChar"    = "\\"
      }
    }

    columns {
      name = "invoice_id"
      type = "string"
    }
    columns {
      name = "invoice_date"
      type = "string"
    }
    columns {
      name = "customer_id"
      type = "string"
    }
    columns {
      name = "amount"
      type = "string"
    }
  }
}

resource "aws_glue_catalog_table" "bronze_invoices" {
  name          = "bronze_invoices"
  database_name = aws_glue_catalog_database.invoices.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "EXTERNAL"                         = "TRUE"
    "parquet.compression"              = "SNAPPY"
    "projection.enabled"               = "true"
    "projection.partition_ts.type"     = "injected"
    "storage.location.template"        = "s3://${var.data_bucket_name}/bronze/invoices/partition_ts=$${partition_ts}"
  }

  storage_descriptor {
    location      = "s3://${var.data_bucket_name}/bronze/invoices/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
      parameters = {
        "serialization.format" = "1"
      }
    }

    columns {
      name = "invoice_id"
      type = "string"
    }
    columns {
      name = "invoice_date"
      type = "date"
    }
    columns {
      name = "customer_id"
      type = "string"
    }
    columns {
      name = "amount"
      type = "decimal(18,2)"
    }
    columns {
      name = "source_file"
      type = "string"
    }
    columns {
      name = "processed_at"
      type = "timestamp"
    }
  }

  partition_keys {
    name = "partition_ts"
    type = "string"
  }
}

resource "aws_glue_catalog_table" "silver_invoices" {
  name          = "silver_invoices"
  database_name = aws_glue_catalog_database.invoices.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "EXTERNAL"                         = "TRUE"
    "parquet.compression"              = "SNAPPY"
    "projection.enabled"               = "true"
    "projection.partition_ts.type"     = "injected"
    "storage.location.template"        = "s3://${var.data_bucket_name}/silver/invoices/partition_ts=$${partition_ts}"
  }

  storage_descriptor {
    location      = "s3://${var.data_bucket_name}/silver/invoices/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
      parameters = {
        "serialization.format" = "1"
      }
    }

    columns {
      name = "invoice_id"
      type = "string"
    }
    columns {
      name = "invoice_date"
      type = "date"
    }
    columns {
      name = "customer_id"
      type = "string"
    }
    columns {
      name = "amount"
      type = "decimal(18,2)"
    }
    columns {
      name = "amount_eur"
      type = "decimal(18,2)"
    }
    columns {
      name = "invoice_month"
      type = "string"
    }
    columns {
      name = "source_file"
      type = "string"
    }
    columns {
      name = "processed_at"
      type = "timestamp"
    }
  }

  partition_keys {
    name = "partition_ts"
    type = "string"
  }
}

resource "aws_glue_catalog_table" "gold_invoices_summary" {
  name          = "gold_invoices_summary"
  database_name = aws_glue_catalog_database.invoices.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "EXTERNAL"                         = "TRUE"
    "parquet.compression"              = "SNAPPY"
    "projection.enabled"               = "true"
    "projection.partition_ts.type"     = "injected"
    "storage.location.template"        = "s3://${var.data_bucket_name}/gold/invoices_summary/partition_ts=$${partition_ts}"
  }

  storage_descriptor {
    location      = "s3://${var.data_bucket_name}/gold/invoices_summary/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
      parameters = {
        "serialization.format" = "1"
      }
    }

    columns {
      name = "customer_id"
      type = "string"
    }
    columns {
      name = "invoice_month"
      type = "string"
    }
    columns {
      name = "invoice_count"
      type = "bigint"
    }
    columns {
      name = "total_amount"
      type = "decimal(18,2)"
    }
    columns {
      name = "total_amount_eur"
      type = "decimal(18,2)"
    }
  }

  partition_keys {
    name = "partition_ts"
    type = "string"
  }
}
