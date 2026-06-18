FROM public.ecr.aws/lambda/python:3.12

COPY src/requirements-lambda.txt .
RUN pip install -r requirements-lambda.txt --no-cache-dir

COPY src/ ${LAMBDA_TASK_ROOT}/src/

CMD ["src.jobs.invoice_handler.handler"]
