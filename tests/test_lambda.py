"""Smoke test: invoca una Lambda real en AWS."""
import json

import pytest
from botocore.exceptions import ClientError

from aws_session import get_client


@pytest.mark.aws
def test_lambda_invoke():
    client = get_client("lambda")
    try:
        response = client.invoke(
            FunctionName="mi-lambda",
            Payload=b'{}',
        )
        status = response["StatusCode"]
        payload = json.loads(response["Payload"].read())
        print(f"  OK - StatusCode: {status}")
        print(f"  Payload: {payload}")
    except ClientError as e:
        print(f"  ERROR - {e.response['Error']['Code']}: {e.response['Error']['Message']}")


if __name__ == "__main__":
    test_lambda_invoke()
