#!/bin/bash

cd /opt/clickhouse

# добавляем монтирование /usr/share/zoneinfo в сервис clickhouse
python3 - <<'PY'
import yaml
p = "docker-compose.yml"
d = yaml.safe_load(open(p))
svc = d["services"]["clickhouse"]
vols = svc.setdefault("volumes", [])
if not any("/usr/share/zoneinfo" in str(v) for v in vols):
    vols.append("/usr/share/zoneinfo:/usr/share/zoneinfo:ro")
yaml.safe_dump(d, open(p, "w"), sort_keys=False, allow_unicode=True)
print("mount zoneinfo добавлен")
PY

docker compose down
docker compose up -d
sleep 30
curl -s http://127.0.0.1:8123/ping   # должно быть: Ok.
docker ps --filter name=clickhouse   # статус healthy
