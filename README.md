# FitChain — Plataforma de dados para uma cadeia de ginásios

Projeto **individual** de **Complementos de Bases de Dados** (UMAIA, 2026/2027),
realizado com aprovação do docente para trabalho individual.
Núcleo relacional em PostgreSQL 16 com PL/pgSQL, triggers e transações;
plano de recuperação; parte documental em MongoDB; séries temporais em
TimescaleDB.

## Requisitos

| Ferramenta | Versão | Para |
|---|---|---|
| PostgreSQL + `psql` | 16 ou superior | `sql/`, `concurrency/`, `recovery/` |
| MongoDB + `mongosh` | 6 ou superior | `nosql/mongodb/` |
| TimescaleDB | 2.x sobre PostgreSQL 16 | `nosql/timeseries/` |

Com Docker (opcional):
```bash
docker run -d --name fitchain-mongo -p 27017:27017 mongo:7
docker run -d --name fitchain-ts -p 5433:5432 -e POSTGRES_PASSWORD=pg timescale/timescaledb:latest-pg16
```

## Como correr tudo a partir de uma base de dados vazia

### 1. PostgreSQL (Partes A a D)
Como superutilizador (`postgres`):
```bash
./run_all.sh
```
O script apaga e cria a base de dados `fitchain` e corre `sql/00` a
`sql/08` por ordem, com `ON_ERROR_STOP`. A saída de cada ficheiro fica
em `logs/`. No fim deve aparecer `Todos os testes passaram.`

Sem bash (Windows, SQL Shell):
```sql
CREATE DATABASE fitchain;
\c fitchain
\i 'C:/caminho/fitchain-db/sql/00_roles_schema.sql'
\i 'C:/caminho/fitchain-db/sql/01_tables.sql'
-- ... e assim até 08_tests.sql, sempre por ordem
```

| Ficheiro | Conteúdo | Requisitos |
|---|---|---|
| `sql/00_roles_schema.sql` | esquema `gym`, roles `gym_app` e `gym_analyst` | A4 |
| `sql/01_tables.sql` | 11 tabelas e restrições | A2, A3 |
| `sql/02_seed.sql` | dados gerados (≈ 38 000 check-ins) | A5 |
| `sql/03_queries.sql` | 12 queries (uma CTE recursiva) | A6 |
| `sql/04_views_indexes.sql` | 3 views, 3 índices com EXPLAIN ANALYZE, GRANTs | A7, A8, A4 |
| `sql/05_functions_procedures.sql` | 4 funções e 4 procedimentos | B1–B5 |
| `sql/06_triggers.sql` | 7 triggers de 6 tipos | C1, C3 |
| `sql/07_transactions.sql` | operações atómicas, teste de atomicidade, SAVEPOINT | D1, D2, D4 |
| `sql/08_tests.sql` | 42 testes positivos e negativos | C2 |

### 2. Concorrência (D3)
Abrir duas janelas `psql -d fitchain` e seguir os passos numerados de
`concurrency/T1.sql` e `concurrency/T2.sql`, alternando. Resultado
esperado em `docs/concurrency_log.md`.

### 3. Backup e restauro (E1)
```bash
./recovery/backup.sh fitchain                       # cria backups/fitchain_<data>.dump
./recovery/restore.sh backups/fitchain_<data>.dump fitchain_restore fitchain
```
O restauro cria a base de dados `fitchain_restore` e compara as linhas
de cada tabela com a origem. Exemplo em `docs/restore_log.txt`.

### 4. MongoDB (F1, F2)
```bash
for f in nosql/mongodb/0*.js; do mongosh "mongodb://localhost:27017/fitchain" "$f"; done
```

### 5. TimescaleDB (F3)
```bash
psql -h localhost -p 5433 -U postgres -c "CREATE DATABASE fitchain_ts"
for f in nosql/timeseries/0*.sql; do psql -h localhost -p 5433 -U postgres -d fitchain_ts -f "$f"; done
```

## Estrutura
```
README.md               este ficheiro
run_all.sh              corre sql/00..08 numa base de dados nova
AI_USE.md               declaração de uso de IA
docs/                   relatório, diagrama ER, registos de execução
sql/                    00_roles_schema.sql ... 08_tests.sql
concurrency/            T1.sql, T2.sql
recovery/               backup.sh, restore.sh, recovery_plan.md
nosql/mongodb/          scripts mongosh e justificação do modelo
nosql/timeseries/       TimescaleDB: esquema, carga e queries
```

As passwords das roles em `00_roles_schema.sql` são só para
desenvolvimento local.
