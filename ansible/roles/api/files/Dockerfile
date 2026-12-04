FROM python:3.13-slim
RUN pip install --no-cache-dir flask gunicorn "psycopg[binary]"
COPY app.py /srv/
WORKDIR /srv
CMD ["gunicorn", "-b", "0.0.0.0:8443", "--certfile", "/tls/api.crt", "--keyfile", "/tls/api.key", "app:app"]