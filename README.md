# FitChain — Plataforma de dados para uma cadeia de ginásios

Projeto **individual** de **Complementos de Bases de Dados**.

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

