-- Одна общая Postgres-инстанция на всю организацию pf/*.
-- Каждый сервис получает свою БД под суперпользователем postgres/postgres —
-- это НЕ меняет учётку security/security (создаётся отдельно ниже), чтобы
-- security-service продолжал работать без изменений.

CREATE DATABASE notifications;
CREATE DATABASE prayer_time;
CREATE DATABASE task;
CREATE DATABASE scheduler;
CREATE DATABASE user_service;
CREATE DATABASE storage_service;

CREATE USER security WITH PASSWORD 'security';
CREATE DATABASE security OWNER security;
GRANT ALL PRIVILEGES ON DATABASE security TO security;
