# Framework Specification

## Project Structure

```text
project/

├── specs/
├── infra/
├── src/
├── tests/
├── docs/
└── data/
```

## Infrastructure Structure

```text
infra/

├── s3/
├── iam/
├── lambda/
├── glue/
├── athena/
└── monitoring/
```

## Framework Principles

### Modular First

Every AWS service must have its own infrastructure module.

### Reproducibility

Projects must be deployable from source control.

### Documentation

Architecture decisions must be documented.

### Cost Awareness

Projects must support complete teardown.
