#!/bin/bash
# Blue-green steps run by Jenkins on the production server.
#   blue-green.sh start <tag>   start devxbd:<tag> on the idle colour and wait until healthy
#   blue-green.sh switch        point the web-server container at that colour, stop the old one
#   blue-green.sh rollback      bring back the previous container and switch to it
set -euo pipefail

APP_DIR=${APP_DIR:-/opt/devxbd}
DRAIN=${DRAIN:-30}
export APP_NAME=${APP_NAME:-devxbd}
export WEB_PORT=${WEB_PORT:-8001}
LEGACY=${LEGACY:-$APP_NAME}          # single container used before blue-green
WEB=$APP_NAME-web-server

cd "$APP_DIR"
ACTIVE=web/active.inc
compose() { docker compose -p "$APP_NAME-bg" -f docker-compose.yml "$@"; }
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
answers() { curl -fsS -o /dev/null --max-time 20 --retry 5 --retry-delay 1 --retry-all-errors "http://127.0.0.1:$1/"; }
point_to() { echo "set \$app $APP_NAME-$1;" > "$ACTIVE"; }

# Without a web-server container nothing is live yet, even if an earlier run left active.inc
if [ ! -f "$ACTIVE" ] || ! docker inspect "$WEB" >/dev/null 2>&1; then old=none new=blue
elif grep -q -- "-blue;" "$ACTIVE"; then old=blue new=green
elif grep -q -- "-green;" "$ACTIVE"; then old=green new=blue
else echo "Cannot tell the live colour from $ACTIVE"; exit 1
fi

healthy() {
  compose up -d --no-deps --no-build --wait --wait-timeout 120 "$@" "$new"
}

fail_new() {
  echo "$new failed the health check; live traffic is unchanged ($old)"
  compose logs --tail 40 "$new" || true
  compose stop "$new" || true
  exit 1
}

# Test the web-server config from inside a throwaway container, so no host port is needed
pretest() {
  local name=$WEB-pretest ok=no
  docker rm -f "$name" >/dev/null 2>&1 || true
  if compose run -d --no-deps --name "$name" web >/dev/null; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      if docker exec "$name" wget -qO /dev/null -T 10 http://127.0.0.1/; then ok=yes; break; fi
      sleep 1
    done
    [ $ok = yes ] || docker logs --tail 20 "$name" || true
  fi
  docker rm -f "$name" >/dev/null 2>&1 || true
  [ $ok = yes ]
}

# First switch only: test the web-server, then take over the public port
first_switch() {
  point_to "$new"
  if ! pretest; then
    rm -f "$ACTIVE"
    echo "web-server pre-test failed; live traffic is unchanged"; exit 1
  fi
  compose create --no-recreate web || { rm -f "$ACTIVE"; echo "could not create web-server; live traffic is unchanged"; exit 1; }
  had_legacy=no
  if running "$LEGACY"; then had_legacy=yes; echo "Stopping $LEGACY to free port $WEB_PORT"; docker stop -t 2 "$LEGACY" >/dev/null; fi
  if ! compose start web || ! answers "$WEB_PORT"; then
    compose stop web || true; rm -f "$ACTIVE"
    [ $had_legacy = yes ] && docker start "$LEGACY"
    echo "web-server could not take over port $WEB_PORT"; exit 1
  fi
}

switch() {
  [ "$(docker inspect -f '{{.State.Health.Status}}' "$APP_NAME-$new" 2>/dev/null)" = healthy ] ||
    { echo "$new is not healthy; not switching"; exit 1; }
  if [ "$old" = none ]; then
    first_switch
    echo "Live: $new"
    return
  fi
  backup=$(cat "$ACTIVE")
  point_to "$new"
  compose up -d --no-deps --no-recreate web
  if ! docker exec "$WEB" nginx -t -q || ! docker exec "$WEB" nginx -s reload || ! answers "$WEB_PORT"; then
    echo "$backup" > "$ACTIVE"; docker exec "$WEB" nginx -s reload || true
    echo "Switch failed; restored $old"; exit 1
  fi
  echo "Live: $new. Draining $old for ${DRAIN}s"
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
    [ "$old" != none ] && [ -n "$(compose ps -aq "$new")" ] || { echo "No previous container to roll back to"; exit 1; }
    healthy --no-recreate || fail_new
    switch
    ;;
  *)
    echo "usage: $0 start <tag> | switch | rollback"; exit 2
    ;;
esac
