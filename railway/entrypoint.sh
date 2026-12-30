#!/bin/bash
# Railway wrapper for the official freikin/dawarich image. Replaces upstream's
# docker/web-entrypoint.sh (same steps: wait for Postgres, db:migrate, data:migrate, db:seed,
# then Puma with Sidekiq embedded) and adds, in order:
#   1. too little memory or a missing/short setting -> notice page, nothing started
#   2. uploads, imports and exports (ActiveStorage) and the watched-imports folder on the volume
#   3. Postgres and Redis checked first: wrong password, no PostGIS or no answer -> notice page,
#      retried every 15 s, so Dawarich starts by itself once they answer
#   4. empty database: ADMIN_EMAIL / ADMIN_PASSWORD must be usable before anything is created;
#      the admin is created before the web server starts, because upstream's /setup page lets
#      the first visitor become the admin while there is no account
#   5. if Dawarich stops, a notice page says so and it is started again
# The notice page answers 200 on every path, so the deploy stays green and shows the reason.
# Compare with docker/web-entrypoint.sh upstream at each upgrade.
set -u
R=/usr/local/share/railway
NOTICE=/tmp/railway-notice.txt
MIN_MB="${DAWARICH_MIN_MEMORY_MB:-450}"
DB_WAIT_SEC="${DB_WAIT_SEC:-120}"
export PORT="${PORT:-3000}"
APP_PATH="${APP_PATH:-/var/app}"
cd "$APP_PATH" || exit 1
# As upstream's entrypoints do: the gems live where the image's bundle config says.
unset BUNDLE_PATH BUNDLE_BIN

log() { echo "[railway] $*"; }
notice_pid=""
app_pid=""

show_notice() { # title, body (paragraphs separated by blank lines)
  printf '%s\n%s\n' "$1" "$2" > "$NOTICE"
  if [ -z "$notice_pid" ] || ! kill -0 "$notice_pid" 2>/dev/null; then
    node "$R/notice.mjs" "$NOTICE" &
    notice_pid=$!
  fi
}
stop_notice() {
  if [ -n "$notice_pid" ]; then
    kill "$notice_pid" 2>/dev/null; wait "$notice_pid" 2>/dev/null; notice_pid=""
  fi
}
stop_all() {
  # Puma stops Sidekiq's embedded threads itself (jobs in flight go back to the queue).
  [ -n "$app_pid" ] && kill -TERM "$app_pid" 2>/dev/null
  stop_notice
  [ -n "$app_pid" ] && wait "$app_pid" 2>/dev/null
  exit 0
}
trap stop_all TERM INT

hold() { # title, body: show the notice until the next deploy
  log "$1"
  printf '%s\n' "$2" | sed '/^$/d; s/^/[railway]   /'
  show_notice "$1" "$2"
  while :; do sleep 3600 & wait $!; done
}

# 1. Memory and settings.
lim=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
if [ "$lim" != max ] && [ "$lim" -lt $((MIN_MB * 1024 * 1024)) ]; then
  hold "Dawarich needs more memory" "This service has $((lim / 1024 / 1024)) MB. Dawarich runs its web server and its background jobs (imports, stats, tracks) in one Ruby process and needs at least ${MIN_MB} MB.

Raise the memory limit of this service in Railway (Settings, Resources) and redeploy."
fi

# Under 1 GB (Railway's Free plan gives 0.5 GB): YJIT's compiled code and two job threads were
# the difference between finishing a 60,000-point import and being killed at 0.5 GB.
if [ "$lim" != max ] && [ "$lim" -lt 1000000000 ]; then
  export RUBY_YJIT_ENABLE=0
  : "${BACKGROUND_PROCESSING_CONCURRENCY:=1}"
  log "memory limit $((lim / 1024 / 1024)) MB: YJIT off, ${BACKGROUND_PROCESSING_CONCURRENCY} job thread(s); 1 GB is recommended for imports"
fi
export BACKGROUND_PROCESSING_CONCURRENCY="${BACKGROUND_PROCESSING_CONCURRENCY:-2}"

missing=""
for v in DATABASE_HOST DATABASE_NAME DATABASE_USERNAME DATABASE_PASSWORD REDIS_URL; do
  [ -n "${!v:-}" ] || missing="$missing $v"
done
skb="${SECRET_KEY_BASE:-}"
[ "${#skb}" -ge 32 ] || missing="$missing SECRET_KEY_BASE"
otp=0
for v in OTP_ENCRYPTION_PRIMARY_KEY OTP_ENCRYPTION_DETERMINISTIC_KEY OTP_ENCRYPTION_KEY_DERIVATION_SALT; do
  [ -n "${!v:-}" ] && otp=$((otp + 1))
done
if [ "$otp" != 0 ] && [ "$otp" != 3 ]; then
  missing="$missing (OTP_ENCRYPTION_*: set all three or none)"
fi
if [ -n "$missing" ]; then
  hold "Dawarich is missing a setting" "These variables are empty or too short:$missing

The database ones come from the bundled PostGIS service and REDIS_URL from the Redis service. SECRET_KEY_BASE signs sign-in sessions and must be a long random value, for example \`\${{secret(128, \"0123456789abcdef\")}}\`. Fix them and redeploy."
fi

# Host check: Rails answers 403 for a host that isn't listed. The Railway domain is always
# allowed; a custom domain goes into APPLICATION_HOSTS (comma-separated).
hosts="${APPLICATION_HOSTS:-}"
for h in "${RAILWAY_PUBLIC_DOMAIN:-}" "${RAILWAY_PRIVATE_DOMAIN:-}" localhost 127.0.0.1 ::1; do
  [ -n "$h" ] || continue
  case ",${hosts// /}," in *",$h,"*) ;; *) hosts="${hosts:+$hosts,}$h" ;; esac
done
export APPLICATION_HOSTS="$hosts"
# Links in emails use DOMAIN; default to the first host.
[ -n "${DOMAIN:-}" ] || export DOMAIN="${hosts%%,*}"
log "allowed hosts: $APPLICATION_HOSTS"

# 2. Volume: ActiveStorage files (imports, exports, photos, posters, videos) and the folder
#    that Dawarich watches for files to import.
DATA="${RAILWAY_VOLUME_MOUNT_PATH:-/data}"
if mkdir -p "$DATA/storage" "$DATA/watched" 2>/dev/null && [ -w "$DATA/storage" ]; then
  if [ ! -L "$APP_PATH/storage" ]; then
    cp -an "$APP_PATH/storage/." "$DATA/storage/" 2>/dev/null
    rm -rf "$APP_PATH/storage"; ln -s "$DATA/storage" "$APP_PATH/storage"
  fi
  mkdir -p "$APP_PATH/tmp/imports"
  if [ ! -L "$APP_PATH/tmp/imports/watched" ]; then
    rm -rf "$APP_PATH/tmp/imports/watched"; ln -s "$DATA/watched" "$APP_PATH/tmp/imports/watched"
  fi
else
  log "warning: $DATA is not writable; imports and exports will be lost on the next deploy (attach a volume at $DATA)"
fi
rm -f "$APP_PATH/tmp/pids/server.pid"

# 3. Postgres (with PostGIS) and Redis.
DATABASE_PORT="${DATABASE_PORT:-5432}"; export DATABASE_PORT
psql_q() { # database, sql
  PGPASSWORD="$DATABASE_PASSWORD" PGCONNECT_TIMEOUT=5 psql -h "$DATABASE_HOST" -p "$DATABASE_PORT" \
    -U "$DATABASE_USERNAME" -d "$1" -tAqX -v ON_ERROR_STOP=1 -c "$2" 2>&1
}
check_db() { # sets res; returns 0 ok, 10 auth, 11 no database, 12 unreachable, 14 no PostGIS, 13 other
  res=$(psql_q "$DATABASE_NAME" "select count(*) from pg_available_extensions where name = 'postgis'")
  local rc=$?
  if [ $rc -ne 0 ]; then
    case "$res" in
      *"password authentication failed"*|*"role \""*"\" does not exist"*|*"no password supplied"*) return 10 ;;
      *"database \""*"\" does not exist"*)
        # upstream creates the database when it is missing
        if psql_q postgres "create database \"$DATABASE_NAME\"" >/dev/null; then
          log "created database $DATABASE_NAME"; check_db; return $?
        fi
        return 11 ;;
      *"could not translate host name"*|*"Connection refused"*|*"timeout expired"*|*"No route to host"*|*"the database system is"*|*"Network is unreachable"*|*"server closed the connection"*) return 12 ;;
      *) return 13 ;;
    esac
  fi
  [ "$res" = 0 ] && return 14
  return 0
}
waited=0
while :; do
  check_db; rc=$?
  [ $rc -eq 0 ] && break
  detail=$(printf '%s' "$res" | head -n 3 | tr '\n' ' ')
  case $rc in
    10) show_notice "Dawarich can't sign in to its database" "Postgres refused the user \`${DATABASE_USERNAME}\`: ${detail}

DATABASE_USERNAME and DATABASE_PASSWORD on this service must match the PostGIS service (\`\${{PostGIS.POSTGRES_USER}}\` and \`\${{PostGIS.POSTGRES_PASSWORD}}\`). Fix them and redeploy; this page retries every 15 seconds." ;;
    11) show_notice "Dawarich's database doesn't exist" "Postgres has no database called \`${DATABASE_NAME}\` and the user can't create it: ${detail}

Set DATABASE_NAME to \`\${{PostGIS.POSTGRES_DB}}\` (or create the database) and redeploy. This page retries every 15 seconds." ;;
    12) if [ "$waited" -ge "$DB_WAIT_SEC" ]; then
          show_notice "Dawarich is waiting for its database" "Postgres at \`${DATABASE_HOST}:${DATABASE_PORT}\` hasn't answered for ${waited} seconds (${detail}).

Check that the PostGIS service is running and that DATABASE_HOST is \`\${{PostGIS.RAILWAY_PRIVATE_DOMAIN}}\`. Dawarich starts by itself as soon as the database answers."
        fi ;;
    14) show_notice "Dawarich's database has no PostGIS" "The Postgres server at \`${DATABASE_HOST}\` doesn't have the PostGIS extension, which Dawarich needs for every map and distance. Railway's standard Postgres image doesn't include it.

Point the database variables at the template's PostGIS service (image \`postgis/postgis\`) and redeploy. This page retries every 15 seconds." ;;
    *)  show_notice "Dawarich can't use its database" "${detail}

This page retries every 15 seconds." ;;
  esac
  log "database not ready ($rc): $detail"
  sleep 15 & wait $!
  waited=$((waited + 15))
done
log "database ready (PostGIS available)"

waited=0
while :; do
  res=$(ruby "$R/check-redis.rb" 2>&1); rc=$?
  [ $rc -eq 0 ] && break
  detail=${res#*detail=}
  case $rc in
    10) show_notice "Dawarich can't sign in to Redis" "Redis refused the password in REDIS_URL: ${detail}

With the bundled Redis, REDIS_URL is \`redis://default:\${{Redis.REDIS_PASSWORD}}@\${{Redis.RAILWAY_PRIVATE_DOMAIN}}:6379\`. Fix it and redeploy; this page retries every 15 seconds." ;;
    12) if [ "$waited" -ge "$DB_WAIT_SEC" ]; then
          show_notice "Dawarich is waiting for Redis" "Redis hasn't answered for ${waited} seconds (${detail}). It holds Dawarich's job queue and cache.

Check that the Redis service is running and that REDIS_URL points at it. Dawarich starts by itself as soon as Redis answers."
        fi ;;
    *)  show_notice "Dawarich can't use Redis" "${detail}

REDIS_URL must look like \`redis://default:PASSWORD@HOST:6379\`. This page retries every 15 seconds." ;;
  esac
  log "redis not ready ($rc): $detail"
  sleep 15 & wait $!
  waited=$((waited + 15))
done
log "redis ready"

# 4. First admin: required while the database has no user.
users=$(psql_q "$DATABASE_NAME" "select count(*) from users" 2>/dev/null)
case "$users" in ''|*[!0-9]*) users=0 ;; esac
log "user accounts: $users"
if [ "$users" = 0 ]; then
  email=$(printf '%s' "${ADMIN_EMAIL:-}" | tr -d ' ')
  if ! printf '%s' "$email" | grep -Eq '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'; then
    hold "Dawarich needs an admin email" "The database has no account yet, and ADMIN_EMAIL (\`${ADMIN_EMAIL:-}\`) is not an email address. Nothing has been created.

Set ADMIN_EMAIL to the address you will sign in with and redeploy."
  fi
  pw="${ADMIN_PASSWORD:-}"
  if [ "${#pw}" -lt 12 ]; then
    hold "Dawarich needs a longer admin password" "The database has no account yet, and ADMIN_PASSWORD is shorter than 12 characters (Dawarich's minimum). Nothing has been created.

Set ADMIN_PASSWORD to 12 or more characters (the template generates one) and redeploy."
  fi
fi

# 5. Migrations, first admin + seeds, then Puma (Sidekiq embedded). A failed step shows a notice
#    and is tried again a minute later; if Puma stops it is started again.
setup() {
  log "running database migrations"
  bundle exec rails db:migrate || return $?
  log "running data migrations"
  bundle exec rake data:migrate || return $?
  log "first admin and seeds"
  # a rake task, not `rails runner`: rake doesn't eager-load the app, so the seeds (country,
  # region and time-zone shapes) have more room under a 0.5 GB limit
  bundle exec rake railway:setup || return $?
}
while :; do
  setup > >(tee /tmp/railway-setup.log) 2>&1; rc=$?
  [ $rc -eq 0 ] && break
  why="It exited with code $rc."
  [ "$rc" = 137 ] && why="It was killed (code 137), most likely for running out of memory. Give the service more memory in Settings, Resources."
  if grep -Eq 'recovery mode|terminated abnormally|server closed the connection unexpectedly|the database system is (starting up|shutting down)' /tmp/railway-setup.log 2>/dev/null; then
    why="The database restarted in the middle of it, which usually means the PostGIS service ran out of memory. Give PostGIS more memory in its Settings, Resources (1 GB is plenty) and check its Deploy Logs for \"terminated by signal 9\"."
  fi
  show_notice "Dawarich's database setup failed" "$why The reason is in this service's Deploy Logs, just above the line \"[railway] setup failed\".

It is tried again every minute."
  log "setup failed (code $rc); trying again in 60 s"
  sleep 60 & wait $!
done
stop_notice

while :; do
  started=$(date +%s)
  log "starting Dawarich"
  bundle exec rails server -p "$PORT" -b '::' &
  app_pid=$!
  wait "$app_pid"; rc=$?
  app_pid=""
  delay=30; [ $(( $(date +%s) - started )) -ge 120 ] && delay=5
  why="It exited with code $rc."
  [ "$rc" = 137 ] && why="It was killed (code 137), most likely for running out of memory. Give the service more memory in Settings, Resources."
  show_notice "Dawarich stopped" "$why The reason is in this service's Deploy Logs, just above the line \"[railway] Dawarich stopped\".

It is started again in a few seconds."
  log "Dawarich stopped (code $rc); starting it again in ${delay} s"
  sleep "$delay" & wait $!
  until check_db; do sleep 5 & wait $!; done
  stop_notice
done
