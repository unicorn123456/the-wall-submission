#!/bin/bash
set -e
python -c "from app import initialize; initialize()"
exec gunicorn -w 2 --bind 0.0.0.0:8080 --access-logfile - --error-logfile - app:app
