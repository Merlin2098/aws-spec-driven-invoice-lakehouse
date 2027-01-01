"""Smoke test: verifica conectividad con Athena y lista workgroups."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import pytest
from aws_session import get_client


@pytest.mark.aws
def test_athena_connection():
    athena = get_client("athena")
    response = athena.list_work_groups()
    workgroups = [wg["Name"] for wg in response["WorkGroups"]]
    print(f"  OK - workgroups encontrados: {workgroups}")


if __name__ == "__main__":
    test_athena_connection()
