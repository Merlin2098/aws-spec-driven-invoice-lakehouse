# Data Generation Specification

## Purpose

Generate synthetic invoice datasets for demonstrations,
testing, and validation of the Invoice Lakehouse platform.

Generated datasets must resemble realistic business invoices
while remaining fully synthetic.

---

## Generator Technology

Python

---

## Output Format

CSV

---

## Output Location

data/input/

---

## Dataset Size

Default:

* 100 invoice records

Configurable:

* 10
* 100
* 1000
* 10000

---

## Invoice Schema

| Column       | Type    |
| ------------ | ------- |
| invoice_id   | string  |
| invoice_date | date    |
| customer_id  | string  |
| amount       | decimal |
| currency     | string  |
| country      | string  |

> **Note:** `currency` and `country` are **intentional extra columns** not covered by the
> validation contract (`src/contracts/invoices_contract.json`). The pipeline ignores them —
> the contract only validates `invoice_id`, `invoice_date`, `customer_id`, and `amount`.
> They simulate a realistic scenario where the source CSV contains additional fields that
> the pipeline does not need to process. The Glue `landing_invoices` table also catalogs
> only the four contractual columns.

---

## Valid Record Rules

Generated valid invoices must:

* Have unique invoice IDs
* Contain valid dates
* Contain positive amounts
* Include customer identifiers
* Use supported currencies

---

## Invalid Record Generation

The generator must support intentionally creating invalid records.

Supported invalid scenarios:

### Missing Invoice ID

invoice_id is null or empty.

### Invalid Date

invoice_date contains invalid date values.

### Negative Amount

amount is less than zero.

### Missing Customer

customer_id is null or empty.

---

## Dataset Composition

Default distribution:

* 80% valid invoices
* 20% invalid invoices

---

## Randomization

Use deterministic random seeds.

Default seed:

42

This ensures reproducible demo executions.

---

## Sample Customers

Generate customer identifiers using:

* CUSTOMER001
* CUSTOMER002
* CUSTOMER003
* ...

---

## Amount Range

Minimum:

10

Maximum:

10000

---

## Supported Countries

* US
* PE
* BR
* CL
* MX

---

## Supported Currencies

* USD
* PEN

---

## Deliverables

The generator produces a **single file** `data/input/invoices.csv` containing
valid and invalid records **shuffled together**. No separate valid/invalid files
are produced — the mix is intentional so the dataset reflects a realistic
ingestion scenario where the pipeline discovers and separates quality issues at
runtime.

---

## Reproducibility Requirement

Running the generator multiple times with the same seed
must produce identical datasets.
