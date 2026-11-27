#!/usr/bin/env bash
# =====================================================================
# FitChain | run_all.sh
# Cria a base de dados do zero e corre todos os scripts SQL por ordem.
# Uso:  ./run_all.sh            (usa PGHOST/PGUSER/PGPORT do ambiente)
# =====================================================================
set -euo pipefail
DB="${DB:-fitchain}"
cd "$(dirname "$0")"

mkdir -p logs
dropdb --if-exists "$DB"
createdb "$DB"

for f in sql/0*.sql; do
  echo "==> $f"
  psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" > "logs/$(basename "$f" .sql).log" 2>&1 \
    || { echo "ERRO em $f (ver logs/$(basename "$f" .sql).log)"; tail -5 "logs/$(basename "$f" .sql).log"; exit 1; }
done

echo
echo "Testes PASS: $(grep -c 'PASS' logs/08_tests.log)"
grep -q "TODOS OS TESTES PASSARAM" logs/08_tests.log && echo "==> Todos os testes passaram."
