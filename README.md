# Invoice Lakehouse

Pipeline en AWS que recibe facturas en CSV, separa las válidas de las inválidas y deja
los totales por cliente y mes listos para consultar con SQL. Subir el archivo es el único
paso manual.

Sustituye la revisión manual de facturas: cada fila rechazada queda guardada con su motivo,
y las válidas se convierten, se normalizan y se agregan solas.

## Cómo funciona

```mermaid
flowchart TD
    csv([CSV de facturas]) --> landing[(Landing<br/>CSV original)]
    landing --> v{{invoice-validator}}
    v -->|filas inválidas| rejected[(Rejected<br/>CSV + motivo)]
    v -->|filas válidas| bronze[(Bronze<br/>Parquet)]
    bronze --> bs{{invoice-bronze-to-silver}}
    bs --> silver[(Silver<br/>+ euros, mes, cliente normalizado)]
    silver --> sg{{invoice-silver-to-gold}}
    sg --> gold[(Gold<br/>totales por cliente y mes)]
    gold --> athena[Athena SQL]
```

Los cilindros son carpetas de un mismo bucket S3 y los hexágonos son funciones Lambda.
Cada vez que aparece un archivo en una carpeta, S3 lanza la Lambda siguiente. Ninguna
Lambda llama a otra.

## Ejemplo: un archivo de principio a fin

Estos son los resultados reales de procesar [examples/invoices.csv](examples/invoices.csv).

**1. Landing.** Llega un CSV con cinco facturas, dos de ellas incorrectas:

| invoice_id | invoice_date | customer_id | amount |
|---|---|---|---|
| INV-001 | 2026-06-17 | acme-corp | 1500.00 |
| INV-002 | 2026-06-17 | globex | -50.00 |
| INV-003 | | | |
| INV-004 | 2026-06-18 | acme-corp | 500.00 |
| INV-005 | 2026-06-20 | globex | 800.00 |

**2. Validación.** Una fila es válida si tiene `invoice_id`, `customer_id`, una fecha
`YYYY-MM-DD` y un importe mayor que cero. Tres filas pasan a Bronze y dos a Rejected:

| invoice_id | rejection_reason |
|---|---|
| INV-002 | amount -50.00 is not greater than zero |
| INV-003 | invoice_date is null; customer_id is null or empty; amount is null |

**3. Silver.** Se añaden el importe en euros (tasa fija de 0.92) y el mes, y el cliente
pasa a mayúsculas:

| invoice_id | customer_id | amount | amount_eur | invoice_month |
|---|---|---|---|---|
| INV-001 | ACME-CORP | 1500.00 | 1380.00 | 2026-06 |
| INV-004 | ACME-CORP | 500.00 | 460.00 | 2026-06 |
| INV-005 | GLOBEX | 800.00 | 736.00 | 2026-06 |

**4. Gold.** Una fila por cliente y mes:

| customer_id | invoice_month | invoice_count | total_amount | total_amount_eur |
|---|---|---|---|---|
| ACME-CORP | 2026-06 | 2 | 2000.00 | 1840.00 |
| GLOBEX | 2026-06 | 1 | 800.00 | 736.00 |

**5. Consulta.** En AWS, esa tabla se consulta desde Athena. Cada ejecución tiene su propia
partición `partition_ts` (fecha y hora), y el filtro es obligatorio en Bronze, Silver y Gold:

```sql
SELECT customer_id, invoice_month, total_amount_eur
FROM invoices_db.gold_invoices_summary
WHERE partition_ts = '20260617143022';
```

Si el mismo archivo llega dos veces, la segunda se omite y los totales no se duplican.

## Pruébalo en local, sin AWS

Necesitas [uv](https://docs.astral.sh/uv/) y `make`.

```bash
make init   # instala las dependencias
make demo   # procesa el ejemplo anterior y muestra cada capa
make test   # tests unitarios
```

`make demo` ejecuta el mismo código que se despliega en Lambda contra un S3 simulado. Para
usar tu propio archivo: `uv run python scripts/demo.py mi_archivo.csv`.

Sin `make`, usa `uv sync`, `uv run python scripts/demo.py` y `uv run pytest`.

## Por qué "spec-driven"

El comportamiento se define primero en `specs/`, y el código y la infraestructura se
escriben a partir de ahí. Para saber qué debe hacer el sistema se lee la spec; para saber
cómo lo hace, el código.

| Pregunta | Spec | Implementación |
|---|---|---|
| ¿Qué problema resuelve? | [business-spec](specs/business/business-spec.md) | |
| ¿Cuándo es válida una factura? | [validation-spec](specs/data/validation-spec.md) | [validator.py](src/jobs/validator.py) |
| ¿Cómo avanza un archivo entre capas? | [processing-spec](specs/data/processing-spec.md) | [src/jobs/](src/jobs/) |
| ¿Qué tablas quedan para consultar? | [data-product-spec](specs/data/data-product-spec.md) | [infra/glue/](infra/glue/) |
| ¿Qué recursos de AWS se crean? | [infrastructure-spec](specs/platform/infrastructure-spec.md) | [infra/](infra/) |

## Estructura del repositorio

```
specs/      qué debe hacer el sistema
src/jobs/   código de las tres Lambdas
infra/      Terraform, un módulo por servicio de AWS
docker/     imagen que comparten las tres Lambdas
tests/      tests unitarios y, en tests/aws/, pruebas contra AWS
scripts/    demo local y publicación de la imagen
examples/   CSV de ejemplo
docs/       arquitectura y problemas conocidos
```

## Desplegar en AWS

Crea recursos que pueden tener coste. Necesitas AWS CLI configurado, Terraform ≥ 1.5 y Docker.

```bash
# 1. Repositorio de imágenes: Lambda necesita que la imagen exista antes
terraform -chdir=infra init
terraform -chdir=infra apply -target=module.ecr

# 2. Construir y subir la imagen
make docker-push

# 3. El resto de la infraestructura
terraform -chdir=infra apply -var="image_tag=$(git rev-parse --short HEAD)"

# 4. Comprobar el pipeline completo
uv run python tests/aws/smoke/e2e_medallion.py

# 5. Borrar todo al terminar
terraform -chdir=infra destroy
```

El paso 4 sube un CSV, revisa las capas en S3, consulta Athena y guarda los logs en
`logs/e2e/`.

## Más información

- [Arquitectura](docs/architecture.md): esquemas, módulos y decisiones de diseño
- [Problemas conocidos](docs/known-issues.md)
- [Guía de replicación](specs/ANALYSIS.md): despliegue paso a paso
- [Build prompt](docs/build-prompt.md): prompt para reconstruir el proyecto con un agente de IA a partir de las specs
