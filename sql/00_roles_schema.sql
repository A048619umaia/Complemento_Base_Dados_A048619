-- =====================================================================

-- Fuso horário do negócio, para as horas das aulas e das entradas.
DO $$ BEGIN
  EXECUTE format('ALTER DATABASE %I SET timezone = %L', current_database(), 'Europe/Lisbon');
END $$;
SET timezone = 'Europe/Lisbon';

-- Recomeçar do zero: apaga o esquema e tudo o que está dentro dele.
DROP SCHEMA IF EXISTS gym CASCADE;
CREATE SCHEMA gym;


DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gym_app') THEN
    CREATE ROLE gym_app LOGIN PASSWORD 'app_dev_password';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gym_analyst') THEN
    CREATE ROLE gym_analyst LOGIN PASSWORD 'analyst_dev_password';
  END IF;
END $$;


REVOKE ALL ON SCHEMA gym FROM PUBLIC;
GRANT USAGE ON SCHEMA gym TO gym_app, gym_analyst;


ALTER DEFAULT PRIVILEGES IN SCHEMA gym REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- Cada role trabalha diretamente no esquema gym.
ALTER ROLE gym_app     SET search_path = gym;
ALTER ROLE gym_analyst SET search_path = gym;

