#!/bin/sh
# Creates the three service roles and databases. Safe to run again and again (idempotent).
#
# Runs in two places:
#   - docker compose: as /docker-entrypoint-initdb.d/10-init.sh (unix socket, PGUSER defaults to POSTGRES_USER)
#   - Kubernetes: in the postgres-init Job (TCP, PGHOST/PGUSER/PGPASSWORD are set)
#
# Needs these environment variables (passwords are never stored in Git):
#   USERS_DB_PASSWORD  EVENTS_DB_PASSWORD  ENGAGEMENT_DB_PASSWORD
set -eu

: "${USERS_DB_PASSWORD:?USERS_DB_PASSWORD is not set}"
: "${EVENTS_DB_PASSWORD:?EVENTS_DB_PASSWORD is not set}"
: "${ENGAGEMENT_DB_PASSWORD:?ENGAGEMENT_DB_PASSWORD is not set}"

# create_db <role> <password> <database>
create_db() {
  psql -v ON_ERROR_STOP=1 -v name="$1" -v pw="$2" -v db="$3" -d postgres <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'name', :'pw') WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'name')\gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'name', :'pw')\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'name') WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db')\gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'db')\gexec
SQL
}

create_db users_app "$USERS_DB_PASSWORD" users_db
create_db events_app "$EVENTS_DB_PASSWORD" events_db
create_db engagement_app "$ENGAGEMENT_DB_PASSWORD" engagement_db

echo "databases ready: users_db events_db engagement_db"
