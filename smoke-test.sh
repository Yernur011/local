#!/usr/bin/env bash
# Последовательный smoke-test всех микросервисов pf/* локально.
#
# Порядок вызовов и порты — см. README.md этого репозитория и
# server.port каждого сервиса. Предполагается, что уже подняты:
#   - инфраструктура: docker compose up -d (в этой директории)
#   - сами микросервисы: user-service (8081), prayer-time-service (8082),
#     task-service (8083), scheduler-service (8084), notification-service (8085),
#     storage-service (8089), workflow-service (8090)
#
# security/auth (8080) сейчас не используются — их место займёт Keycloak,
# поэтому self-service эндпоинты (требуют @AuthenticationPrincipal Jwt) в этот
# скрипт не включены: без реального токена от Keycloak они падают с 500
# ("Нет аутентифицированного пользователя в security context"), а не с
# осмысленной бизнес-ошибкой — это ограничение среды, не баг сервисов.
#
# Использование: ./smoke-test.sh
set -euo pipefail

USER_ID="e7b0c112-9801-4122-b5e2-45308f230190"
TODAY="$(date +%F)"
TOMORROW="$(date -v+1d +%F 2>/dev/null || date -d '+1 day' +%F)"

hr() { printf '\n========== %s ==========\n' "$1"; }

# ---------------------------------------------------------------------------
# 1. Health-check всех сервисов
# ---------------------------------------------------------------------------
hr "1. Health checks"
for kv in "user-service:8081" "prayer-time-service:8082" "task-service:8083" \
          "scheduler-service:8084" "notification-service:8085" \
          "storage-service:8089" "workflow-service:8090"; do
  name="${kv%%:*}"; port="${kv##*:}"
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 3 "http://localhost:$port/actuator/health")
  echo "$name ($port): $code"
done

# ---------------------------------------------------------------------------
# 2. prayer-time-service — публичное чтение (без токена)
# ---------------------------------------------------------------------------
hr "2. prayer-time-service: GET /api/v1/prayer-times"
curl -s -w "\n-> %{http_code}\n" \
  "http://localhost:8082/api/v1/prayer-times?latitude=43.222&longitude=76.8512&date=$TODAY&method=MWL"

hr "2b. prayer-time-service: GET /api/v1/prayer-times/range"
curl -s -w "\n-> %{http_code}\n" \
  "http://localhost:8082/api/v1/prayer-times/range?latitude=43.222&longitude=76.8512&startDate=$TODAY&endDate=$TOMORROW&method=MWL"

# ---------------------------------------------------------------------------
# 3. Internal (сервис-сервис, без токена) — состояние на старте: пусто/404,
#    это ожидаемо, пока никто не прошёл self-service флоу через Keycloak.
# ---------------------------------------------------------------------------
hr "3a. task-service: GET /tasks/active (internal)"
curl -s -w "\n-> %{http_code}\n" \
  "http://localhost:8083/tasks/active?userId=$USER_ID&date=$TODAY"

hr "3b. user-service: GET /users/batches/active (internal)"
curl -s -w "\n-> %{http_code}\n" "http://localhost:8081/users/batches/active"

hr "3c. user-service: GET /profiles/{userId} (internal, 404 пока юзера нет)"
curl -s -w "\n-> %{http_code}\n" "http://localhost:8081/profiles/$USER_ID"

hr "3d. prayer-time-service: GET /prayer-times (internal, 404 пока нет location-события)"
curl -s -w "\n-> %{http_code}\n" \
  "http://localhost:8082/prayer-times?userId=$USER_ID&date=$TODAY"

# ---------------------------------------------------------------------------
# 4. scheduler-service — самодостаточный internal-флоу (данные передаются
#    прямо в теле запроса, не требует предварительного состояния в других
#    сервисах) — лучший способ проверить rescheduling engine без Keycloak.
# ---------------------------------------------------------------------------
hr "4. scheduler-service: POST /schedule/rebuild"
curl -s -w "\n-> %{http_code}\n" -X POST "http://localhost:8084/schedule/rebuild" \
  -H "Content-Type: application/json" \
  -d "{
    \"userId\": \"$USER_ID\",
    \"date\": \"$TODAY\",
    \"prayerTimes\": {\"FAJR\":\"05:00\",\"DHUHR\":\"12:30\",\"ASR\":\"16:00\",\"MAGHRIB\":\"19:00\",\"ISHA\":\"20:30\"},
    \"activeTemplates\": [
      {\"id\":\"t1\",\"userId\":\"$USER_ID\",\"title\":\"Почитать книгу\",\"type\":\"FLEXIBLE\",\"rule\":\"1/30/ASR\"},
      {\"id\":\"t2\",\"userId\":\"$USER_ID\",\"title\":\"Созвон\",\"type\":\"TIME_BASED\",\"rule\":\"15:00/60\"}
    ],
    \"forceRebuild\": true
  }"

# ---------------------------------------------------------------------------
# 5. storage-service — квоты (admin-флоу, не требует currentUserId())
# ---------------------------------------------------------------------------
hr "5a. storage-service: POST /v1/quota (создать шаблон квоты)"
# Уникальный title на каждый запуск — POST /v1/quota падает 422, если title уже занят.
QUOTA_RESP=$(curl -s -X POST "http://localhost:8089/v1/quota" \
  -H "Content-Type: application/json" \
  -d "{\"title\":\"smoke-test-quota-$(date +%s)\",\"limit\":104857600}")
echo "$QUOTA_RESP"
QUOTA_ID=$(echo "$QUOTA_RESP" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4 || true)
echo "quota id: ${QUOTA_ID:-<не получен>}"

hr "5b. storage-service: POST /v1/quota-user (привязать квоту юзеру)"
curl -s -w "\n-> %{http_code}\n" -X POST "http://localhost:8089/v1/quota-user" \
  -H "Content-Type: application/json" \
  -d "{\"userId\":\"$USER_ID\",\"quotaId\":\"$QUOTA_ID\"}"

hr "5c. storage-service: GET /v1/quota-user/{userId}"
curl -s -w "\n-> %{http_code}\n" "http://localhost:8089/v1/quota-user/$USER_ID"

# ---------------------------------------------------------------------------
# 6. notification-service
# ---------------------------------------------------------------------------
hr "6a. notification-service: GET /notifications/log"
curl -s -w "\n-> %{http_code}\n" --max-time 5 "http://localhost:8085/notifications/log?size=10"

hr "6b. notification-service: POST /notifications (ожидаем 422 — юзера нет в проекции)"
curl -s -w "\n-> %{http_code}\n" --max-time 8 -X POST "http://localhost:8085/notifications" \
  -H "Content-Type: application/json" \
  -d "{\"action\":\"CONFIRM_PASSWORD\",\"idempotencyKey\":\"smoke-test-$(date +%s)\",\"userId\":\"$USER_ID\",\"payload\":{\"email\":\"test@example.com\",\"code\":\"123456\"}}"

# ---------------------------------------------------------------------------
# 7. workflow-service — реальный запуск Temporal-воркфлоу
# ---------------------------------------------------------------------------
hr "7a. workflow-service: POST /admin/workflows/{userId}/start"
curl -s -w "\n-> %{http_code}\n" -X POST "http://localhost:8090/admin/workflows/$USER_ID/start" \
  -H "Content-Type: application/json" \
  -d '{"timezone":"Asia/Almaty"}'

sleep 2

hr "7b. workflow-service: GET /admin/workflows/{userId}/status"
curl -s -w "\n-> %{http_code}\n" "http://localhost:8090/admin/workflows/$USER_ID/status"

# ---------------------------------------------------------------------------
# 8. Self-service API (требуют реальный JWT от Keycloak — TOKEN ниже пуст,
#    оставлено для справки на будущее, когда Keycloak будет поднят).
# ---------------------------------------------------------------------------
hr "8. Self-service (пропущено — нет Keycloak/TOKEN)"
TOKEN="${TOKEN:-}"
if [ -z "$TOKEN" ]; then
  echo "TOKEN не задан — пропускаю self-service вызовы. Пример команд ниже (для справки):"
  cat <<'EOF'
  curl -s "$BASE_USER/api/v1/users/me" -H "Authorization: Bearer $TOKEN"
  curl -s -X PUT "$BASE_USER/api/v1/users/me/location" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d '{"latitude":43.238949,"longitude":76.889709,"city":"Almaty","country":"Kazakhstan","calculationMethod":"MWL"}'
  curl -s -X POST "$BASE_TASK/api/v1/tasks/templates" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d '{"categoryId":"00000000-0000-0000-0000-000000000001","title":"Чтение Корана","priority":"MEDIUM","estimatedDurationMinutes":20,"floating":true,"anchorPrayer":"FAJR","anchorRelation":"AFTER","anchorOffsetMinutes":20,"recurrenceType":"DAILY"}'
  curl -s -X POST "$BASE_STORAGE/v1/uploads" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d '{"taskId":"task-1","fileName":"report.pdf","contentType":"application/pdf","size":20971520}'
EOF
else
  BASE_USER="http://localhost:8081"; BASE_TASK="http://localhost:8083"; BASE_STORAGE="http://localhost:8089"
  hr "8a. user-service: GET /api/v1/users/me"
  curl -s -w "\n-> %{http_code}\n" "$BASE_USER/api/v1/users/me" -H "Authorization: Bearer $TOKEN"
  hr "8b. user-service: PUT /api/v1/users/me/location"
  curl -s -w "\n-> %{http_code}\n" -X PUT "$BASE_USER/api/v1/users/me/location" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    -d '{"latitude":43.238949,"longitude":76.889709,"city":"Almaty","country":"Kazakhstan","calculationMethod":"MWL"}'
  hr "8c. task-service: POST /api/v1/tasks/templates"
  curl -s -w "\n-> %{http_code}\n" -X POST "$BASE_TASK/api/v1/tasks/templates" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    -d '{"categoryId":"00000000-0000-0000-0000-000000000001","title":"Чтение Корана","priority":"MEDIUM","estimatedDurationMinutes":20,"floating":true,"anchorPrayer":"FAJR","anchorRelation":"AFTER","anchorOffsetMinutes":20,"recurrenceType":"DAILY"}'
fi

hr "Done"
