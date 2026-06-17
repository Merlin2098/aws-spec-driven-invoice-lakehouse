# Análisis Técnico: Invoice Lakehouse — Estado SDD

> **Fecha:** 2026-06-16
> **Alcance:** Revisión de coherencia entre `specs/`, `infra/`, `src/`, y `ai/skills/`.
> **Objetivo:** Identificar brechas que impidan derivar infraestructura reproducible desde las specs.

---

## Resumen Ejecutivo

El proyecto declara una arquitectura **Invoice Lakehouse event-driven** en sus specs:
ficheros de factura subidos a S3 → Lambda invocada por evento `ObjectCreated` → validación
y separación en capas Landing / Bronze / Silver / Rejected → consulta SQL vía Athena.

Sin embargo, al contrastar specs, código e infraestructura surgen **tres clases de problema**
que impiden usar las specs como contrato accionable:

| Clase | Descripción | Severidad |
|-------|-------------|-----------|
| A | Incoherencias internas entre specs y skills | Alta |
| B | Specs incompletas / no accionables | Alta |
| C | Deriva spec ↔ implementación | Media (backlog) |

Los hallazgos de clase A y B se corrigen en esta fase. Los de clase C se registran
como backlog para fases 2 y 3.

---

## Clase A — Incoherencias entre specs y skills

### A1. Duplicado exacto: `cloud-spec.md` = `infrastructure-spec.md`

`specs/platform/cloud-spec.md` y `specs/platform/infrastructure-spec.md` eran
**archivos idénticos** titulados "Infrastructure Specification". Una spec sin contenido
propio no aporta distinción conceptual.

**Corrección aplicada:** `cloud-spec.md` reescrita para cubrir el **plano AWS**
(región, cuenta, servicios, cuotas), diferenciándola de `infrastructure-spec.md`
que cubre el plano Terraform / IaC.

---

### A2. Modelo de capas contradictorio

`data-product-spec.md` define **Landing / Bronze / Silver / Rejected**.

Los skills `ai/skills/aws/s3_data_lake.md` y `ai/skills/data/etl_patterns.md`
describen el patrón genérico **Bronze / Silver / Gold**.

El proyecto **no usa capa Gold** — los registros inválidos van a Rejected, no a Gold.
Gold es un patrón de referencia genérico; no aplica a este pipeline.

**Corrección aplicada:**
- `data-product-spec.md` añade nota explícita "este proyecto no usa capa Gold".
- `s3_data_lake.md` y `etl_patterns.md` incluyen nota de aplicabilidad al proyecto.

---

### A3. Versioning de S3 contradictorio

`ai/skills/aws/s3_data_lake.md` indicaba "Enable versioning" como best practice.

`infrastructure-spec.md` exige entorno **efímero / destroyable**.
`AGENTS.md` (SPEC-009) prohíbe S3 versioning por defecto.
`infra/variables.tf` lo deshabilita por defecto (`enable_artifact_bucket_versioning = false`).

Habilitar versioning en un entorno efímero impide `terraform destroy` sin
vaciado manual del bucket, incrementa costos y contradice el principio de destroyabilidad.

**Corrección aplicada:** `s3_data_lake.md` actualizado para indicar que versioning
se habilita **solo cuando se justifique explícitamente** (no en entornos efímeros / demo).

---

### A4. Dominio inconsistente: `invoices` (specs) vs `orders` (código)

Las specs describen el dominio **invoices**. Los artefactos de `src/` pertenecen al
dominio **orders** (boilerplate del template de proyecto):

| Artefacto | Dominio actual | Dominio esperado |
|-----------|----------------|------------------|
| `src/contracts/orders_contract.json` | orders | invoices |
| `src/transformations/orders_to_curated.sql` | orders | invoices |
| `src/config/job_config.yaml` | orders | invoices |
| `src/jobs/example_job.py` | genérico | invoice_handler |

**Estado:** registrado como backlog C4 (fase 2 — código). No se corrige código en esta fase.

---

## Clase B — Specs incompletas / no accionables

### B1. `processing-spec.md` — trigger S3 y Lambda sin detalle suficiente

La spec nombraba "AWS Lambda" y "S3 ObjectCreated" pero no definía:

- **Prefijo de entrada** que dispara el evento (crítico: sin prefijo explícito,
  cualquier escritura en el bucket — incluyendo las salidas Bronze/Silver — puede
  re-invocar la función en bucle).
- **Formato de entrada** (CSV, JSON, Parquet).
- **Idempotencia**: qué ocurre si el mismo fichero se sube dos veces.
- **Ruta de rechazo / DLQ**: qué sucede si Lambda falla.

> **Referencia AWS oficial:** [Tutorial: Using an Amazon S3 trigger to invoke a Lambda function](https://docs.aws.amazon.com/lambda/latest/dg/with-s3-example.html) —
> "to avoid a Lambda function running in a loop, use two buckets, or configure
> the trigger to only apply to a prefix used for incoming objects."
>
> El patrón de Terraform requiere `aws_lambda_permission` con
> `principal = "s3.amazonaws.com"` y `source_arn` del bucket, más
> `aws_s3_bucket_notification` apuntando a la función.

**Corrección aplicada:** `processing-spec.md` ampliada con prefijo de entrada
`landing/incoming/`, detalle de trigger, formato CSV, idempotencia por `ETag`,
y ruta de rechazo hacia la capa Rejected.

---

### B2. Query Layer — Athena sin Glue catalog, workgroup ni result location

`data-product-spec.md` mencionaba "Athena will be used for SQL-based analytical access"
sin especificar los recursos requeridos por AWS:

- **Glue Data Catalog database** — Athena requiere un catálogo con tablas `EXTERNAL`
  que mapeen la ubicación S3 y el schema de cada capa.
- **Query result location** — Athena obliga a una `output_location` en S3 para
  almacenar resultados de queries. Sin ella, las queries fallan.
- **Workgroup** — permite establecer `bytes_scanned_cutoff_per_query` para
  prevenir scans completos costosos en dev (sin límite, un query sin filtro de
  partición puede escanear GB de datos).

> **Referencia AWS oficial:** [Understanding tables, databases, and the data catalog in Athena](https://docs.aws.amazon.com/athena/latest/ug/understanding-tables-databases-and-the-data-catalog.html) —
> "Athena uses the AWS Glue Data Catalog to store metadata such as table and column names."
> Las tablas deben ser `EXTERNAL` con `LOCATION` apuntando al path S3 de la capa.

**Corrección aplicada:** `data-product-spec.md` y `processing-spec.md` ampliadas
con Glue database, tablas externas, workgroup y result location como requisitos explícitos.

---

### B3. Particionado no definido

Ninguna spec definía el esquema de partición de los datos en S3. El skill
`ai/skills/data/athena_patterns.md` asume `partition_date=YYYY-MM-DD` y tiene
ejemplos de partition projection, pero ese supuesto no estaba en ninguna spec.

Sin particionado explícito, Athena hace full-scan en cada query — inaceptable
incluso en demo.

**Corrección aplicada:** `data-product-spec.md` define `partition_date=YYYY-MM-DD`
como columna de partición canónica para las capas Bronze y Silver.

---

### B4. `cloud-spec.md` sin contenido propio

Cubierto en A1. Reescrita con:
- Región: `us-east-1` (por defecto; variable en Terraform).
- Modelo de cuenta: cuenta AWS única, entorno aislado por tags.
- Servicios utilizados: S3, Lambda, AWS Glue Data Catalog, Amazon Athena,
  CloudWatch Logs, SNS, AWS Budgets, IAM.
- Límites relevantes: Lambda timeout máximo 15 min (configurar ≤ 5 min para
  este pipeline); Athena cobra por bytes escaneados (usar workgroup con cutoff).

---

### B5. Contrato de invoices solo en prosa

`validation-spec.md` definía columnas y reglas en Markdown pero no existía un
contrato versionable en formato JSON (como `src/contracts/orders_contract.json`
para el dominio orders).

**Corrección aplicada:** `validation-spec.md` ampliada con el schema JSON del
contrato de invoices y la ruta esperada del artefacto (`src/contracts/invoices_contract.json`).
La generación del fichero JSON en `src/` queda para la fase 2.

---

## Clase C — Deriva spec ↔ implementación (backlog)

| ID | Hallazgo | Fase |
|----|----------|------|
| C1 | `infra/` no implementa el lakehouse: sin buckets Landing/Bronze/Silver/Rejected, sin Lambda, sin notificación S3, sin Glue DB, sin Athena workgroup | Fase 2 — Infra |
| C2 | `framework-spec.md` exige módulos por servicio (`infra/s3`, `infra/iam`, `infra/lambda`, `infra/glue`, `infra/athena`, `infra/monitoring`); `infra/` es plano (sin módulos) | Fase 2 — Infra |
| C3 | `AGENTS.md` SPEC-009 obliga a generar `tests/aws/` con scripts de precheck y smoke; `tests/` está vacío | Fase 3 — Tests |
| C4 | Artefactos de `src/` pertenecen al dominio `orders`; deben migrarse a `invoices` | Fase 2 — Código |

---

## Matriz de Trazabilidad

| Objetivo de negocio (`business-spec.md`) | Spec que lo cubre | Artefacto AWS esperado | Estado |
|------------------------------------------|-------------------|----------------------|--------|
| Automatizar validación de facturas | `processing-spec`, `validation-spec` | Lambda + S3 trigger | Pendiente (C1) |
| Separar válidas e inválidas | `processing-spec`, `data-product-spec` | S3 buckets Bronze + Rejected | Pendiente (C1) |
| Habilitar consulta SQL analítica | `data-product-spec` (Query Layer) | Athena workgroup + Glue DB + tablas externas | Pendiente (C1) |
| Reducir intervención manual | `processing-spec` (event-driven) | S3 ObjectCreated → Lambda | Pendiente (C1) |
| Infraestructura deployable y destruible | `infrastructure-spec` | Terraform modules + `force_destroy` | Parcial (`infra/main.tf` sin lakehouse) |
| Facturas válidas en capas curadas | `data-product-spec` (Bronze/Silver) | S3 Bronze/Silver + Glue tables | Pendiente (C1) |

---

## Backlog priorizado

### Fase 2 — Infraestructura Terraform

1. Módulo `infra/s3/`: 4 buckets (landing, bronze, silver, rejected) + bucket Athena results.
   - `force_destroy = true`, versioning deshabilitado, SSE-AES256, public access block.
   - Estructura de prefijos: `landing/incoming/`, `bronze/invoices/partition_date=YYYY-MM-DD/`,
     `silver/invoices/partition_date=YYYY-MM-DD/`, `rejected/invoices/`.
2. Módulo `infra/lambda/`: función Lambda + `aws_lambda_permission` (principal S3) +
   `aws_s3_bucket_notification` con filtro de prefijo `landing/incoming/`.
3. Módulo `infra/iam/`: rol de ejecución Lambda con permisos mínimos sobre los 4 buckets
   de datos + CloudWatch Logs.
4. Módulo `infra/glue/`: `aws_glue_catalog_database` + tablas externas Bronze y Silver
   con partition projection (`partition_date`).
5. Módulo `infra/athena/`: `aws_athena_workgroup` con `output_location` en bucket results
   y `bytes_scanned_cutoff_per_query = 1073741824` (1 GB).
6. Módulo `infra/monitoring/`: `aws_cloudwatch_log_group` con `retention_in_days`
   para Lambda; alarma de errores; `aws_budgets_budget` ya existente en `main.tf`.

### Fase 3 — Código y tests

1. `src/jobs/invoice_handler.py` — Lambda handler: leer CSV de S3, validar contra
   contrato, escribir Parquet a Bronze/Silver, CSV rechazados a Rejected.
2. `src/contracts/invoices_contract.json` — contrato JSON versionable de invoices.
3. `src/config/invoice_job_config.yaml` — config del pipeline de invoices.
4. `tests/aws/` — scripts SPEC-009: precheck IAM/tags/budget, smoke S3/Lambda/Athena.
5. Tests unitarios del handler (pytest, sin AWS real).

---

## Referencias

- [Tutorial: S3 trigger → Lambda (AWS)](https://docs.aws.amazon.com/lambda/latest/dg/with-s3-example.html)
- [Process S3 event notifications with Lambda (AWS)](https://docs.aws.amazon.com/lambda/latest/dg/with-s3.html)
- [Athena: tables, databases, data catalog (AWS)](https://docs.aws.amazon.com/athena/latest/ug/understanding-tables-databases-and-the-data-catalog.html)
- [Athena workgroup Terraform resource](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/athena_workgroup)
- [S3 bucket notification Terraform resource](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_notification)
- `ai/skills/data/athena_patterns.md` — HCL de referencia para workgroup y partition projection
- `ai/skills/aws/lambda_functions.md` — patrones Lambda event-driven
- `AGENTS.md` — SPEC-009: obligaciones de log groups, budgets, tags, tests/aws/
