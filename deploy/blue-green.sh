#!/bin/bash
# Blue-green steps run by Jenkins on the production server.
#   blue-green.sh start <tag>   start devxbd:<tag> on the idle colour and health-check it
#   blue-green.sh switch        point Nginx at the idle colour, then stop the old one
#   blue-green.sh rollback      bring back the previous container and switch to it
set -euo pipefail

APP_DIR=${APP_DIR:-/opt/devxbd}
UPSTREAM=${UPSTREAM:-/etc/nginx/sites-enabled/devxbd-upstream.conf}
NGINX_TEST=${NGINX_TEST:-nginx -t}
NGINX_RELOAD=${NGINX_RELOAD:-nginx -s reload}
DRAIN=${DRAIN:-30}
export APP_NAME=${APP_NAME:-devxbd}
export BLUE_PORT=${BLUE_PORT:-8001}
export GREEN_PORT=${GREEN_PORT:-8002}

cd "$APP_DIR"
compose() { docker compose -p "$APP_NAME-bg" -f docker-compose.yml "$@"; }

[ -f "$UPSTREAM" ] || { echo "Missing $UPSTREAM (do the first-time setup)"; exit 1; }
if grep -q ":$BLUE_PORT;" "$UPSTREAM"; then
  old=blue new=green port=$GREEN_PORT
elif grep -q ":$GREEN_PORT;" "$UPSTREAM"; then
  old=green new=blue port=$BLUE_PORT
else
  echo "Cannot tell the live colour from $UPSTREAM"; exit 1
fi

healthy() {
  compose up -d --no-build --wait --wait-timeout 120 "$@" "$new" &&
    curl -fsS -o /dev/null --max-time 20 "http://127.0.0.1:$port/"
}

fail_new() {
  echo "$new failed the health check; live traffic stays on $old"
  compose logs --tail 40 "$new" || true
  compose stop "$new" || true
  exit 1
}

switch() {
  curl -fsS -o /dev/null --max-time 20 "http://127.0.0.1:$port/" || { echo "$new is not answering"; exit 1; }
  backup=$(mktemp)
  cp "$UPSTREAM" "$backup"
  echo "upstream ${APP_NAME}_app { server 127.0.0.1:$port; }" > "$UPSTREAM"
  if ! $NGINX_TEST || ! $NGINX_RELOAD; then
    cp "$backup" "$UPSTREAM"; echo "Nginx rejected the change; restored"; exit 1
  fi
  rm -f "$backup"
  echo "Live: $new (port $port). Draining $old for ${DRAIN}s"
  sleep "$DRAIN"
  compose stop "$old"
}

case "${1:-}" in
  start)
    docker tag "$APP_NAME:${2:?image tag required}" "$APP_NAME:latest"
    echo "Live: $old. Starting $new with $APP_NAME:$2"
    healthy || fail_new
    ;;
  switch)
    switch
    ;;
  rollback)
    [ -n "$(compose ps -aq "$new")" ] || { echo "No previous container to roll back to"; exit 1; }
    healthy --no-recreate || fail_new
    switch
    ;;
  *)
    echo "usage: $0 start <tag> | switch | rollback"; exit 2
    ;;
esac
