.PHONY: init demo test lint fmt docker-push

# Instala las dependencias en .venv
init:
	uv sync

# Ejecuta el pipeline completo en local, sin AWS
demo:
	uv run python scripts/demo.py

# Tests unitarios, sin AWS
test:
	uv run pytest

lint:
	uv run ruff check src tests scripts

fmt:
	uv run ruff format src tests scripts

# Construye la imagen de las Lambdas y la sube a ECR
docker-push:
	bash scripts/docker_push.sh
