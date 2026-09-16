# pf/local — общая локальная инфраструктура

Единый `docker-compose.yaml` для всех сервисов организации `pf/*`. Раньше
каждый сервис поднимал свой собственный Postgres/Redis/Kafka в
`.deploy/docker-compose.yaml` на одинаковых портах (5432/6379/9092) — из-за
этого нельзя было одновременно поднять два сервиса без конфликта портов.
Теперь эти файлы удалены из отдельных сервисов, вся инфраструктура — здесь.

## Запуск

```bash
docker compose up -d
```

## Что поднимается

| Сервис          | Порт(ы)        | Назначение                                   |
|------------------|----------------|-----------------------------------------------|
| postgres         | 5432           | Общий Postgres, БД на каждый сервис (см. ниже) |
| redis            | 6379           | Общий Redis                                    |
| redis-insight    | 5540           | UI для Redis                                   |
| kafka            | 9092 (host), 29092 (docker-сеть) | Общий Kafka broker            |
| zookeeper        | —              | Для Kafka                                      |
| akhq             | 38080          | UI для Kafka                                   |
| rustfs           | 9000 (S3 API), 9001 (консоль) | Object storage для storage-service |
| temporal         | 7233           | Оркестратор для workflow-service               |
| temporal-ui      | 8088           | UI для Temporal                                |
| temporal-postgres| —              | Отдельная БД только для Temporal (auto-setup)  |
| keycloak         | 8080           | Issuer для JWT-валидации (`realms/prayflow`), dev-mode, хранит данные в БД `security` (схема `keycloak`) |

## Базы данных в общем Postgres

Создаются автоматически при первом старте (`init-scripts/01-init-databases.sql`,
монтируется в `/docker-entrypoint-initdb.d`). Если volume `postgres_data` уже
существует с прошлого запуска — скрипт не выполнится повторно; для чистого
пересоздания: `docker compose down -v` (удалит данные).

| Сервис               | БД                | Пользователь        |
|-----------------------|-------------------|----------------------|
| notification-service  | `notifications`   | postgres / postgres  |
| prayer-time-service    | `prayer_time`     | postgres / postgres  |
| task-service           | `task`            | postgres / postgres  |
| scheduler-service      | `scheduler`       | postgres / postgres  |
| user-service           | `user_service`    | postgres / postgres  |
| storage-service        | `storage_service` | postgres / postgres  |
| security               | `security`        | security / security  |

Каждый сервис уже настроен на эти имена по умолчанию в своём
`application.yaml` (`localhost:5432/<db-name>`) — ничего дополнительно
прокидывать не нужно при запуске сервиса напрямую с хоста (IDE/`mvn`/`java -jar`).

## Известные ограничения

- Init-скрипт Postgres выполняется только при первом создании volume. Если
  нужно добавить новую БД в уже существующий контейнер — либо
  `docker compose down -v` (снесёт все данные), либо `CREATE DATABASE`
  вручную через `docker exec -it postgres18 psql -U postgres`.
- Все прикладные сервисы запускаются НЕ в этом compose (нет ни одного
  сервисного контейнера, кроме инфраструктуры) — поднимайте их отдельно
  (IDE, `mvn spring-boot:run`, собственный `Dockerfile`/`.deploy`), указывая
  на `localhost:<порт>` из таблицы выше.
