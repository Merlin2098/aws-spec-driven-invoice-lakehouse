# Invoice Lakehouse — Spec-Driven Pipeline

Pipeline de datos de facturas completamente automatizado y desplegado en AWS. Resuelve
un problema concreto: una organización recibe archivos CSV de facturas y en lugar de
validarlos manualmente — lento, inconsistente, propenso a errores — este sistema los
procesa automáticamente, los clasifica, los enriquece y los deja disponibles para
consulta SQL, todo sin intervención humana.

---

## El recorrido de un archivo

### 1. Llegada — capa Landing

Alguien sube un archivo CSV a S3. Ese es el único paso manual:

```
invoice_id, invoice_date, customer_id, amount
INV-001,    2026-06-17,   acme-corp,   1500.00
INV-002,    2026-06-17,   globex,      -50.00   ← inválida
INV-003,    ,             ,                     ← inválida
```

### 2. Validación — Lambda `invoice-validator`

S3 detecta el archivo y dispara la primera Lambda. Aplica el contrato de datos
(`src/contracts/invoices_contract.json`): cada fila debe tener `invoice_id` no vacío,
`invoice_date` en formato `YYYY-MM-DD`, `customer_id` no vacío, y `amount` mayor que cero.

- Filas válidas → **Bronze** (Parquet).
- Filas inválidas → **Rejected** (CSV con columna `rejection_reason`).

Un marcador de idempotencia (`_processed/{etag}.marker`) evita reprocesar el mismo
archivo si se sube dos veces.

### 3. Enriquecimiento — Lambda `invoice-bronze-to-silver`

La escritura en Bronze dispara la segunda Lambda. Agrega tres transformaciones:

- `amount_eur` — conversión a euros (tasa fija 0.92).
- `invoice_month` — período mensual derivado de la fecha (`2026-06-17` → `"2026-06"`).
- `customer_id` normalizado a mayúsculas (`acme-corp` → `ACME-CORP`).

Resultado → **Silver** (Parquet).

### 4. Agregación — Lambda `invoice-silver-to-gold`

La escritura en Silver dispara la tercera Lambda. Genera KPIs pre-calculados por
`(customer_id, invoice_month)`:

```
customer_id | invoice_month | invoice_count | total_amount | total_amount_eur
ACME-CORP   | 2026-06       | 3             | 4500.00      | 4140.00
GLOBEX      | 2026-06       | 1             |  800.00      |  736.00
```

Resultado → **Gold** (Parquet).

### 5. Consulta SQL — Athena + Glue

Las cuatro capas están registradas en Glue como tablas externas. Cualquier analista
puede hacer SQL directamente sobre los datos en S3:

```sql
SELECT customer_id, invoice_month, invoice_count, total_amount_eur
FROM invoices_db.gold_invoices_summary
WHERE partition_ts = '20260617143022'
ORDER BY total_amount_eur DESC;
```

---

## Arquitectura

```
CSV subido a S3
    │
    ▼
[invoice-validator]  ──── filas inválidas ────► rejected/ (CSV + motivo)
    │
    │ filas válidas → Bronze Parquet
    ▼
[invoice-bronze-to-silver]  (amount_eur, invoice_month, customer_id normalizado)
    │
    │ Silver Parquet
    ▼
[invoice-silver-to-gold]  (KPIs agregados por cliente + mes)
    │
    │ Gold Parquet
    ▼
Athena SQL  ◄──── Glue Data Catalog (4 tablas externas)
```

Las tres Lambdas se encadenan automáticamente vía eventos S3. Ninguna llama a la otra
directamente.

| Capa     | Formato | Prefijo S3                                            |
|----------|---------|-------------------------------------------------------|
| Landing  | CSV     | `landing/incoming/`                                   |
| Bronze   | Parquet | `bronze/invoices/partition_ts=YYYYMMDDHHMMSS/`        |
| Silver   | Parquet | `silver/invoices/partition_ts=YYYYMMDDHHMMSS/`        |
| Gold     | Parquet | `gold/invoices_summary/partition_ts=YYYYMMDDHHMMSS/`  |
| Rejected | CSV     | `rejected/invoices/`                                  |

---

## Stack

| Componente | Tecnología |
|---|---|
| Cómputo | AWS Lambda (3 funciones, imagen ECR compartida) |
| Almacenamiento | Amazon S3 |
| Catálogo | AWS Glue Data Catalog |
| Consulta SQL | Amazon Athena |
| Observabilidad | CloudWatch Logs (JSON) + Metric Alarms |
| Costo guardrail | AWS Budgets + Athena `bytes_scanned_cutoff_per_query` |
| IaC | Terraform (7 módulos, backend local) |
| Lenguaje | Python 3.12 |

---

## Despliegue

```bash
# 1. Infraestructura
cd infra
terraform init
terraform apply -var="image_tag=latest"

# 2. Imagen Lambda
cd ..
make docker-push

# 3. Actualizar tag
IMAGE_TAG=$(git rev-parse --short HEAD)
cd infra && terraform apply -var="image_tag=$IMAGE_TAG"

# 4. Verificar
python tests/aws/smoke/e2e_medallion.py

# 5. Destruir
terraform destroy
```

Requisitos: AWS CLI configurado, Terraform ≥ 1.5, Docker Desktop (`linux/amd64`),
Python 3.12 o 3.13.

---

## Tests

```bash
# Unit (sin AWS)
make test

# E2E completo (requiere terraform apply)
python tests/aws/smoke/e2e_medallion.py
```

El test E2E sube un CSV, espera la cadena completa, verifica las 4 capas S3, ejecuta
queries Athena y descarga los logs de CloudWatch de las 3 Lambdas en `logs/e2e/run_*/`.

---

## Documentación

- [docs/architecture.md](docs/architecture.md) — arquitectura detallada, schemas, ADRs
- [docs/known-issues.md](docs/known-issues.md) — issues activos y workarounds
- [specs/ANALYSIS.md](specs/ANALYSIS.md) — guía de replicación y trazabilidad
- [specs/platform/infrastructure-spec.md](specs/platform/infrastructure-spec.md) — pitfalls conocidos de Terraform
