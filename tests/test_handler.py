"""Smoke test: verifica imports y conectividad básica con AWS SDK."""
import pytest
from botocore.exceptions import ClientError, NoCredentialsError

from aws_session import get_client


def test_imports():
    import boto3
    print("boto3:", boto3.__version__)
    print("  OK - imports correctos")


@pytest.mark.aws
def test_aws_connection():
    client = get_client("sts")
    try:
        identity = client.get_caller_identity()
        print(f"  OK - conectado como: {identity['Arn']}")
    except NoCredentialsError:
        print("  ERROR - credenciales no encontradas")
    except ClientError as e:
        print(f"  ERROR - {e.response['Error']['Code']}: {e.response['Error']['Message']}")


if __name__ == "__main__":
    test_imports()
    test_aws_connection()
