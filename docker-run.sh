rm -f /app/tmp/pids/server.pid
# Staging only: its database is a fresh copy of last night's production
# backup on every deploy, so pending migrations are run here each time.
# Production never sets RUN_MIGRATIONS; its migrations are run by hand.
if [ "${RUN_MIGRATIONS:-}" = "on" ]; then
  bundle exec rails db:migrate
fi
rails server -b 0.0.0.0
