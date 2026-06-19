# Invoice Lakehouse — Análisis Técnico y Guía de Replicación

> **Última actualización:** 2026-06-17
> **Alcance:** Estado coherente entre `specs/`, `infra/`, `src/`, `tests/` y `ai/skills/`.
> **Propósito:** Documento de referencia para replicar el laboratorio desde cero.

---

## Resumen del sistema

Pipeline event-driven que procesa facturas (CSV) a través de una arquitectura Medallion
completa (Landing → Bronze → Silver → Gold / Rejected) y las expone para consulta SQL
vía Amazon Athena.

| Componente | Implementación |
|---|---|
| Lenguaje de procesamiento | Python 3.12 |
| Infraestructura como código | Terraform (backend local) |
| Cómputo | 3 AWS Lambda (ECR container image) |
| Almacenamiento | Amazon S3 (bucket único, prefijos por capa) |
| Catálogo | AWS Glue Data Catalog (`invoices_db`) |
| Consulta SQL | Amazon Athena (workgroup `data-platform-dev-invoices`) |
| Observabilidad | CloudWatch Logs (JSON) + CloudWatch Metric Alarms |
| Costo guardrail | AWS Budgets + SNS + Athena `bytes_scanned_cutoff_per_query` |
| Tests | pytest (unit, sin AWS) + Python E2E (`tests/aws/smoke/e2e_medallion.py`) |

---

## Flujo de datos

```
landing/incoming/*.csv
  │
  │  S3 ObjectCreated → invoice-validator
  │
  ├─ valid rows ──► bronze/invoices/partition_ts=YYYYMMDDHHMMSS/*.parquet
  │                   │
  │                   │  S3 ObjectCreated (.parquet) → invoice-bronze-to-silver
  │                   │
  │                   └─► silver/invoices/partition_ts=YYYYMMDDHHMMSS/*.parquet
  │                           │
  │                           │  S3 ObjectCreated (.parquet) → invoice-silver-to-gold
  │                           │
  │                           └─► gold/invoices_summary/partition_ts=YYYYMMDDHHMMSS/*.parquet
  │
  └─ invalid rows ─► rejected/invoices/*.csv  (+rejection_reason)

Idempotencia: bronze/invoices/_processed/{etag}.marker
```

Todas las capas viven en un único bucket S3 (`{project}-{env}-data-{account_id}`).
Un segundo bucket almacena los resultados de Athena.

---

## Requisitos previos para replicar

1. **AWS CLI** configurado con credenciales de una cuenta AWS (perfil o variables de entorno).
2. **Terraform ≥ 1.5** instalado.
3. **Docker Desktop** con soporte `linux/amd64` (BuildKit activo).
4. **Python 3.12 o 3.13** — no usar 3.14 (ver [Known Issues](#known-issues)).
5. **Make** disponible (Git Bash en Windows incluye `make`).
6. Variables de entorno necesarias: `AWS_REGION` (default `us-east-1`), `AWS_ACCOUNT_ID`
   (se usa para nombrar el bucket de datos).
7. **Dataset de prueba** — `data/input/invoices.csv` no está versionado en git (gitignored).
   Generarlo antes del paso 4:
   ```bash
   python src/data_gen/generate_invoices.py --size 100 --seed 42
   ```

---

## Pasos de despliegue

### 1. Aplicar infraestructura base

```bash
cd infra
terraform init
terraform apply -var="image_tag=latest"
```

Recursos creados: S3 (x2), ECR (`{project}-{environment}-invoice-handler`), IAM, Lambda (x3), SQS DLQ (x3), Glue DB + tablas (x4),
Athena workgroup, CloudWatch log groups + alarms, AWS Budget + SNS.

> **Nota:** el primer `apply` crea la función Lambda con `image_tag=latest`. Si la
> imagen no existe aún en ECR, Lambda quedará en estado de error hasta el paso 3 — esto
> es esperado.

### 2. Construir y publicar la imagen ECR

```bash
cd ..          # raíz del repositorio
make docker-push
```

`scripts/docker_push.sh` construye la imagen con `--platform linux/amd64 --provenance=false`
y la publica con dos tags: `latest` y el SHA corto del commit actual.

> **`--provenance=false` es obligatorio.** Docker Desktop en Windows genera por defecto
> un OCI manifest list con attestation, que Lambda rechaza. Esta flag fuerza el formato
> Docker schema v2 (único soportado por Lambda).

### 3. Re-aplicar para actualizar el tag de imagen

```bash
IMAGE_TAG=$(git rev-parse --short HEAD)
cd infra
terraform apply -var="image_tag=$IMAGE_TAG"
```

Las tres funciones Lambda se actualizan al nuevo tag. A partir de aquí el pipeline
está operativo.

### 4. Verificar con el test E2E

```bash
python tests/aws/smoke/e2e_medallion.py
```

El test sube 1 CSV (2 filas válidas + 1 inválida), espera 90 s, verifica Bronze/Silver/Gold/
Rejected en S3, ejecuta queries Athena contra Bronze y Gold, descarga logs de CloudWatch
de las 3 Lambdas, y escanea los logs en busca de errores. Resultado esperado: `[RESULT] PASS`.

```bash
# Si las Lambdas tardan más (cold start, región lejana):
python tests/aws/smoke/e2e_medallion.py --wait-seconds 120 --athena-poll-seconds 120
```

Artefactos del run en `logs/e2e/run_<YYYYMMDDHHMMSS>/`.

### 5. Destruir el entorno

```bash
cd infra
terraform destroy
```

Funciona sin intervención manual gracias a:
- `force_destroy = true` en los buckets S3.
- `force_delete = true` en el repositorio ECR.
- `force_destroy = true` en el workgroup Athena (sin esto, falla si hay queries guardadas).

---

## Partición: `partition_ts`

La clave de partición es una cadena `YYYYMMDDHHMMSS` generada por el validator en el
momento de ejecución. Todas las capas de un mismo run comparten el mismo valor.

Las tablas Glue usan `projection.partition_ts.type = injected`. Consecuencia directa:
**toda query Athena contra Bronze, Silver o Gold debe incluir un filtro estático**:

```sql
SELECT * FROM invoices_db.bronze_invoices
WHERE partition_ts = '20260617143022'
```

Una query sin ese filtro falla con `CONSTRAINT_VIOLATION`. El `partition_ts` real
de un run no puede predecirse antes de ejecutar la Lambda — se obtiene de la clave S3
del objeto Bronze generado:

```
bronze/invoices/partition_ts=20260617143022/archivo.parquet
                              ^^^^^^^^^^^^^^ este valor
```

El test E2E lo resuelve automáticamente inspeccionando el listado S3 tras la ejecución.

---

## Decisiones de diseño relevantes para la replicación

### Una imagen ECR, tres handlers

Las tres Lambdas comparten imagen. Cada función sobreescribe el `CMD` del contenedor:

```hcl
image_config {
  command = ["src.jobs.validator.handler"]   # o bronze_to_silver / silver_to_gold
}
```

Argumento `source_code_hash`, `filename` y `s3_key` deben estar **ausentes** en
funciones de tipo `Image` — incluirlos produce un error del provider de Terraform.

### Singleton de notificaciones S3

Terraform solo permite un `aws_s3_bucket_notification` por bucket. Los tres triggers
están en el mismo recurso. Bronze y Silver incluyen `filter_suffix = ".parquet"` para
evitar que los markers (`.marker`) o los CSVs rejected re-invoquen las Lambdas.

Cada handler también valida internamente el prefijo y sufijo de la clave S3 antes de
procesar (defensa en profundidad).

### Dominio `invoices` vs boilerplate `orders`

El template de proyecto original incluía artefactos del dominio `orders`
(`orders_contract.json`, `orders_to_curated.sql`, `example_job.py`). Todos fueron
migrados o eliminados. El dominio activo es `invoices` en todos los artefactos
(`src/`, `infra/`, `tests/`, `specs/`).

---

## Known Issues

### Python 3.14 — SSL regression en boto3

**Síntoma:** todas las llamadas boto3 fallan con `SSL: CERTIFICATE_VERIFY_FAILED`.

**Causa:** Python 3.14 introdujo validación más estricta de `Basic Constraints` en su
stack SSL. Los certificados intermedios de AWS no marcan esa extensión como crítica,
lo que Python 3.14 rechaza aunque sean válidos para cualquier browser y versión anterior.

**Workaround activo:** `tests/aws_session.py` pasa `verify=False` al crear clientes boto3.
Cifrado activo, pero sin verificación de certificado — aceptable solo en demo local.

**Solución permanente:** usar Python 3.12 o 3.13.

Ver detalle completo en [docs/known-issues.md](../docs/known-issues.md).

---

## Trazabilidad objetivos → implementación

| Objetivo de negocio | Spec | Artefacto | Estado |
|---|---|---|---|
| Automatizar validación de facturas | `processing-spec`, `validation-spec` | `invoice-validator` Lambda + trigger `landing/incoming/` | ✓ |
| Separar filas válidas e inválidas | `processing-spec`, `data-product-spec` | Bronze Parquet + `rejected/invoices/*.csv` | ✓ |
| Enriquecer datos (FX, normalización) | `validation-spec` (Silver schema) | `bronze-to-silver`: `amount_eur`, `invoice_month`, `customer_id.upper()` | ✓ |
| Agregar KPIs por cliente y mes | `data-product-spec` (Gold layer) | `silver-to-gold`: GROUP BY `(customer_id, invoice_month)` | ✓ |
| Consulta SQL analítica | `data-product-spec` (Query Layer) | Athena workgroup + Glue DB + 4 tablas externas | ✓ |
| Pipeline sin intervención manual | `processing-spec` (event-driven) | Cadena S3 ObjectCreated: validator → bronze-to-silver → silver-to-gold | ✓ |
| Infraestructura deployable y destruible | `infrastructure-spec` | 7 módulos Terraform + `force_destroy` en S3, ECR y Athena | ✓ |
| Verificación E2E automatizada | `framework-spec` (Tests) | `e2e_medallion.py`: S3 + Athena + CloudWatch, artefactos por run | ✓ |

---

## Specs de referencia

| Archivo | Contenido |
|---|---|
| `specs/business/business-spec.md` | Objetivos de negocio y casos de uso |
| `specs/platform/cloud-spec.md` | Región, servicios AWS, cuotas relevantes |
| `specs/platform/infrastructure-spec.md` | Terraform, módulos, pitfalls conocidos |
| `specs/data/processing-spec.md` | Triggers S3, idempotencia, DLQ, prefijos |
| `specs/data/validation-spec.md` | Reglas de validación, schema de contrato |
| `specs/data/data-product-spec.md` | Capas Medallion, schemas, Glue/Athena |
| `specs/framework/framework-spec.md` | Estructura de tests, convenciones |
| `specs/generation/generation-spec.md` | Generador de datos sintéticos |
| `docs/architecture.md` | Documento de arquitectura completo (ADRs, schemas, layout) |
| `docs/known-issues.md` | Issues activos y workarounds |
