#!/usr/bin/env bash
# ============================================================
#  Автономный ClickHouse под CPU без AVX2 + подключение стека
#  1c-log-checker (Ubuntu 22.04/24.04)
# ============================================================
set -euo pipefail

CH_DIR="/opt/clickhouse"
CH_PASSWORD="logchecker"        # ← смените на свой пароль!
LOG_DIR="/opt/1c-log-checker/deploy/docker"
TZ_VALUE="ETC/GMT+6"

echo ">>> 1. Определяем уровень инструкций CPU"
have() { grep -qm1 "$1" /proc/cpuinfo; }
V3_OK=no
if have avx2 && have bmi2 && have fma && have bmi1 && have f16c && have movbe; then
  V3_OK=yes
fi
echo "    x86-64-v3 (AVX2/BMI2/FMA): $V3_OK"

if [ "$V3_OK" = "yes" ]; then
  CH_IMAGE="clickhouse/clickhouse-server:26.10.3.7"   # свежий стабильный, v3 доступен
else
  CH_IMAGE="clickhouse/clickhouse-server:26.3.62.3"   # LTS, собран под v2 — ваш случай
fi
echo "    Выбран образ: $CH_IMAGE"

echo ">>> 2. Каталог, сеть docker"
mkdir -p "$CH_DIR"
cd "$CH_DIR"
docker network create infra 2>/dev/null || echo "    сеть infra уже существует"

echo ">>> 3. Генерируем docker-compose.yml"
cat > docker-compose.yml <<EOF
services:
  clickhouse:
    image: ${CH_IMAGE}
    container_name: 1c-log-clickhouse
    restart: unless-stopped
    ulimits:
      nofile:
        soft: 262144
        hard: 262144
    environment:
      CLICKHOUSE_DB: logs
      CLICKHOUSE_USER: logchecker
      CLICKHOUSE_PASSWORD: "${CH_PASSWORD}"
      TZ: ${TZ_VALUE}
    ports:
      - "8123:8123"
      - "9000:9000"
    volumes:
      - ch_data:/var/lib/clickhouse
      - ch_logs:/var/log/clickhouse-server
    healthcheck:
      test: ["CMD-SHELL", "bash -c '</dev/tcp/127.0.0.1/8123' || exit 1"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 60s
    networks: [infra]

networks:
  infra:
    external: true

volumes:
  ch_data:
  ch_logs:
EOF

echo ">>> 4. Запуск"
docker compose up -d

echo ">>> 5. Проверка (ждём до 90 сек)"
for i in $(seq 1 18); do
  if curl -sf http://127.0.0.1:8123/ping >/dev/null 2>&1; then
    echo "    ClickHouse отвечает: $(curl -s http://127.0.0.1:8123/ping)"
    break
  fi
  sleep 5
  [ "$i" = 18 ] && { echo "    НЕ поднялся:"; docker logs 1c-log-clickhouse --tail 30; exit 1; }
done

docker exec 1c-log-clickhouse clickhouse-client \
  --query "SELECT version(), timeZone()"

echo ">>> 6. Переподключаем стек 1c-log-checker на внешний ClickHouse"
HOST_IP=$(hostname -I | awk '{print $1}')
cd "$LOG_DIR"
