#!/usr/bin/env bash
# ============================================================
#  Развёртывание 1c-log-checker БЕЗ встроенного ClickHouse
#  (ClickHouse уже стоит отдельно, /opt/clickhouse)
#  Ubuntu 22.04/24.04, сервер 1С на этой же машине
# ============================================================
set -euo pipefail

# ---------- ПАРАМЕТРЫ ----------
REPO_URL="https://github.com/SteelMorgan/1c-log-checker.git"
REPO_DIR="/opt/1c-log-checker"

LOG_DIRS="/home/usr1cv8/.1cv8/1C/1cv8/srvinfo"   # журнал регистрации (srvinfo)
TECHLOG_DIR="/opt/1c-techlog"                     # куда 1С пишет ТЖ
TZ_VALUE="ETC/GMT+6"
LOG_RETENTION_DAYS=30

# Реквизиты УЖЕ УСТАНОВЛЕННОГО ClickHouse — должны совпадать
# с тем, что задано в /opt/clickhouse/.env
CH_HOST="$(hostname -I | awk '{print $1}')"   # IP этого же сервера
CH_PORT="8123"
CH_DB="logs"
CH_USER="logchecker"
CH_PASSWORD="logchecker"                      # ← обязательно смените/подставьте реальный
# -------------------------------

echo ">>> 1. Docker (если не установлен)"
if ! command -v docker >/dev/null 2>&1; then
  apt-get update -y && apt-get install -y ca-certificates curl git
  curl -fsSL https://get.docker.com | sh
fi
systemctl enable --now docker
docker compose version

echo ">>> 2. Сеть docker"
docker network create infra 2>/dev/null || echo "    сеть infra уже существует"

echo ">>> 3. Каталоги и код проекта"
mkdir -p "$(dirname "$REPO_DIR")" "$TECHLOG_DIR"
if [ ! -d "$REPO_DIR" ]; then
  git clone "$REPO_URL" "$REPO_DIR"
else
  git -C "$REPO_DIR" pull
fi
# каталог ТЖ должен писать пользователь кластера 1С
chown -R usr1cv8:usr1cv8 "$TECHLOG_DIR" 2>/dev/null || \
  echo "    ВНИМАНИЕ: не удалось сменить владельца $TECHLOG_DIR — проверьте имя пользователя кластера"

echo ">>> 4. Конфигурация .env"
cd "$REPO_DIR/deploy/docker"
if [ ! -f .env ]; then
  cp .env.example .env
fi
sed -i "s|^LOG_DIRS=.*|LOG_DIRS=$LOG_DIRS|"                    .env
sed -i "s|^TECHLOG_DIRS=.*|TECHLOG_DIRS=$TECHLOG_DIR|"         .env
sed -i "s|^TECHLOG_CONFIG_DIR=.*|TECHLOG_CONFIG_DIR=$REPO_DIR/configs/techlog/|" .env
sed -i "s|^TZ=.*|TZ=$TZ_VALUE|"                                .env
sed -i "s|^LOG_RETENTION_DAYS=.*|LOG_RETENTION_DAYS=$LOG_RETENTION_DAYS|" .env
for kv in "CLICKHOUSE_HOST=$CH_HOST" "CLICKHOUSE_PORT=$CH_PORT" \
          "CLICKHOUSE_DB=$CH_DB" "CLICKHOUSE_USER=$CH_USER" \
          "CLICKHOUSE_PASSWORD=$CH_PASSWORD"; do
  if grep -q "^${kv%%=*}=" .env; then
    sed -i "s|^${kv%%=*}=.*|${kv}|" .env
  else
    echo "$kv" >> .env
  fi
done
# пароль в .env не должен остаться пустым
if [ -z "$(grep -oP '(?<=^CLICKHOUSE_PASSWORD=).*' .env)" ]; then
  echo "ОШИБКА: пустой CLICKHOUSE_PASSWORD" >&2; exit 1
fi

echo ">>> 5. docker-compose.yml: убираем встроенный ClickHouse и зависимости от него"
python3 - <<'PY'
import yaml
p = "docker-compose.yml"
data = yaml.safe_load(open(p))
removed = data.get("services", {}).pop("clickhouse", None) is not None
for svc in data.get("services", {}).values():
    dep = svc.get("depends_on")
    if isinstance(dep, list) and "clickhouse" in dep:
        dep.remove("clickhouse")
    elif isinstance(dep, dict) and "clickhouse" in dep:
        dep.pop("clickhouse")
yaml.safe_dump(data, open(p, "w"), sort_keys=False, allow_unicode=True)
print("    сервис clickhouse удалён" if removed else "    встроенного clickhouse в compose не было")
PY
# devcontainer-том work_data вне devcontainer не нужен
if grep -q "work_data" docker-compose.yml; then
  python3 - <<'PY'
import yaml
p = "docker-compose.yml"
data = yaml.safe_load(open(p))
data.get("volumes", {}).pop("work_data", None)
for svc in data.get("services", {}).values():
    if isinstance(svc.get("volumes"), list):
        svc["volumes"] = [v for v in svc["volumes"]
                          if not (isinstance(v, str) and "work_data" in v)]
yaml.safe_dump(data, open(p, "w"), sort_keys=False, allow_unicode=True)
print("    том work_data удалён из compose")
PY
fi

echo ">>> 6. cluster_map.yaml (заполните GUID позже — после первой загрузки логов)"
cd "$REPO_DIR"
[ -f configs/cluster_map.yaml ] || { [ -f configs/cluster_map.yaml.example ] && \
  cp configs/cluster_map.yaml.example configs/cluster_map.yaml || touch configs/cluster_map.yaml; }

echo ">>> 7. Настройка ТЖ в 1С (conf.cfg для всех установленных версий платформы)"
CONF_TARGET="$REPO_DIR/configs/techlog/"
CONF_CHANGED=0
for cfg in /opt/1cv8/x86_64/*/conf/conf.cfg; do
  [ -f "$cfg" ] || continue
  if ! grep -q "^ConfLocation=" "$cfg"; then
    echo "ConfLocation=${CONF_TARGET}" >> "$cfg"
    echo "    добавлен ConfLocation в $cfg"
    CONF_CHANGED=1
  elif ! grep -q "^ConfLocation=${CONF_TARGET//\//\/}$" "$cfg"; then
    sed -i "s|^ConfLocation=.*|ConfLocation=${CONF_TARGET}|" "$cfg"
    echo "    обновлён ConfLocation в $cfg"
    CONF_CHANGED=1
  fi
done
if [ "$CONF_CHANGED" = "1" ]; then
  echo "    ЧТОБЫ ПЛАТФОРМА ПОДОБРАЛА НАСТРОЙКИ, ПЕРЕЗАПУСТИТЕ СЕРВЕР 1С:"
  echo "      systemctl restart srv1cv8-8.3.27@default   (имя сервиса проверьте: systemctl list-units 'srv1cv8*')"
fi
# logcfg.xml с настройками событий сгенерирует сам сервис; если нет — см. README проекта

echo ">>> 8. Запуск стека (без ClickHouse)"
cd "$REPO_DIR/deploy/docker"
docker compose up -d --remove-orphans

echo ">>> 9. Проверка"
sleep 15
docker compose ps
echo -n "    ClickHouse (внешний): "; curl -s "http://${CH_HOST}:${CH_PORT}/ping" || echo "НЕ ОТВЕЧАЕТ"
echo
echo -n "    MCP: "; curl -s "http://localhost:8080/health" || echo "не поднялся — смотрите docker logs 1c-log-mcp"
echo
echo "    Таблицы после первой загрузки:"
docker exec 1c-log-clickhouse clickhouse-client --user "$CH_USER" --password "$CH_PASSWORD" \
  --query "SHOW TABLES FROM logs" 2>/dev/null || \
  echo "    (пока пусто — ждите, пока парсер прочитает логи; прогресс: docker logs -f 1c-log-parser)"
echo
echo "Готово. Дашборды: http://${CH_HOST}:3000 (Grafana без авторизации — не открывайте наружу!)"

