-- =====================================================================
-- FitChain | 00_roles_schema.sql
-- Esquema dedicado, roles e privilégios base (requisito A4).
-- Executar como superutilizador (postgres) dentro da base de dados fitchain.
-- =====================================================================

-- Fuso horário do negócio, para as horas das aulas e das entradas.
DO $$ BEGIN
  EXECUTE format('ALTER DATABASE %I SET timezone = %L', current_database(), 'Europe/Lisbon');
END $$;
SET timezone = 'Europe/Lisbon';

-- Recomeçar do zero: apaga o esquema e tudo o que está dentro dele.
DROP SCHEMA IF EXISTS gym CASCADE;
CREATE SCHEMA gym;

-- Roles são globais ao cluster, por isso só se criam se ainda não existirem.
-- As passwords são apenas para desenvolvimento local.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gym_app') THEN
    CREATE ROLE gym_app LOGIN PASSWORD 'app_dev_password';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gym_analyst') THEN
    CREATE ROLE gym_analyst LOGIN PASSWORD 'analyst_dev_password';
  END IF;
END $$;

-- Least privilege: ninguém tem acesso ao esquema por omissão.
REVOKE ALL ON SCHEMA gym FROM PUBLIC;
GRANT USAGE ON SCHEMA gym TO gym_app, gym_analyst;

-- Por omissão, o PostgreSQL deixa qualquer role executar funções novas.
-- Retiramos isso: só quem recebe GRANT EXECUTE (em 05) as pode chamar.
ALTER DEFAULT PRIVILEGES IN SCHEMA gym REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- Cada role trabalha diretamente no esquema gym.
ALTER ROLE gym_app     SET search_path = gym;
ALTER ROLE gym_analyst SET search_path = gym;

-- Resumo dos privilégios (atribuídos no fim de 04 e de 05):
--   gym_app     -> SELECT/INSERT/UPDATE/DELETE nas tabelas de negócio,
--                  EXECUTE nas funções e procedimentos, sem acesso à audit_log.
--   gym_analyst -> só SELECT em duas views agregadas, sem dados pessoais.
