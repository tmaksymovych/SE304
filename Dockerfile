FROM python:3.11-slim

WORKDIR /app

RUN pip install --no-cache-dir psycopg2-binary

COPY refresh_scheduler.py .

CMD ["python", "refresh_scheduler.py"]