#!/bin/sh
set -eu

python -c 'from app import initialize; initialize()'

exec gunicorn \
  --worker-class gthread \
  --workers 2 \
  --threads 2 \
  --bind 0.0.0.0:8080 \
  --timeout 30 \
  --access-logfile - \
  --error-logfile - \
  app:app
