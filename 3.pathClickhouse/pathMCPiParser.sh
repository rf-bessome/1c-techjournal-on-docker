#!/bin/bash

mkdir -p /opt/1c-log-checker/work_data

cd /opt/1c-log-checker/deploy/docker
python3 - <<'PY'
import yaml
p = "docker-compose.yml"
d = yaml.safe_load(open(p))
mount = "/opt/1c-log-checker/work_data:/mnt/work_data"
for name, svc in d.get("services", {}).items():
    vols = svc.get("volumes")
    if not isinstance(vols, list):
        continue
    if any("/mnt/work_data" in str(v) for v in vols):
        continue
    # возвращаем монтирование только там, где оно было (parser, mcp)
    if name in ("log-parser", "mcp-server"):
        vols.append(mount)
yaml.safe_dump(d, open(p, "w"), sort_keys=False, allow_unicode=True)
print("монтирование /mnt/work_data восстановлено")
PY

docker compose up -d --force-recreate
