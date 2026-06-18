# Known Issues

## Python 3.14 SSL regression — boto3 certificate verification failure

**Status:** Open (workaround applied)
**Affected:** All boto3 calls (S3, Athena, CloudWatch, STS, Lambda)
**Python version:** 3.14.x

### Symptom

Any boto3 API call fails with:

```
SSL: CERTIFICATE_VERIFY_FAILED — unable to get local issuer certificate (_ssl.c:1081)
```

### Root cause

Python 3.14 introduced stricter `Basic Constraints` validation in its SSL stack.
Some AWS intermediate certificates do not mark this extension as critical, which
causes Python to reject the certificate chain even though it is valid under
previous Python versions and all major browsers.

Upgrading `certifi` does not resolve the issue — the problem is in Python's
validation logic, not the CA bundle content.

### Why the AWS CLI is unaffected

The AWS CLI uses the OS trust store (Windows Certificate Store / macOS Keychain)
instead of Python's SSL stack. Running `aws sts get-caller-identity` from the
terminal succeeds normally on the same machine where boto3 fails.

### Attempted fix: `truststore`

`truststore` is an official pip-team library that injects the OS trust store
(Windows Certificate Store) into Python's SSL stack — boto3 would then validate
certificates exactly as the AWS CLI does, with full verification intact.

However, `truststore.inject_into_ssl()` is incompatible with the current version
of `botocore`. It patches `SSLContext` in a way that triggers infinite recursion
when botocore sets `ssl_context.options`:

```
RecursionError: maximum recursion depth exceeded
  File "botocore/httpsession.py", line 561, in options
    super(SSLContext, SSLContext).options.__set__(self, value)
    [Previous line repeated 984 more times]
```

### Current workaround

`verify=False` is passed to `boto3.client()` in `tests/aws_session.py`:

```python
# verify=False: Python 3.14 SSL regression workaround. truststore was tested
# but causes RecursionError in botocore's SSLContext patching. See docs/known-issues.md
return boto3.client(service, ..., verify=False)
```

This disables server certificate verification. Connections remain encrypted but
are theoretically susceptible to MITM attacks on untrusted networks. Acceptable
for a local demo environment; not suitable for production.

### Resolution

Remove `verify=False` from `tests/aws_session.py` when any of the following:

- `botocore` releases a fix compatible with `truststore`'s SSL injection, or
- Python releases a patch that fixes the `Basic Constraints` regression, or
- The project is run on Python 3.12 or 3.13, where this issue does not occur.
