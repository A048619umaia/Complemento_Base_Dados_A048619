-- =====================================================================
-- FitChain | 06_triggers.sql
-- Triggers (requisitos C1 e C3). Os testes estão em 08_tests.sql (C2).
--
--  #  Trigger                 Tipo                               Objetivo
--  T1 trg_member_normalize    BEFORE INSERT/UPDATE, por linha    corrige e valida NEW
--  T2 trg_booking_validate    BEFORE INSERT/UPDATE, por linha    regras de reserva
--  T3 trg_booking_counter     AFTER  INSERT/UPDATE/DELETE        dado derivado booked_count
--  T4 trg_audit_*             AFTER  INSERT/UPDATE/DELETE        auditoria (TG_OP, old/new, user, hora)
--  T5 trg_member_plan_update  INSTEAD OF UPDATE na view          view atualizável
--  T6 trg_checkin_capacity    AFTER INSERT, por instrução,       lotação do clube
--                             com transition table
-- =====================================================================
SET search_path = gym;

-- ---------------------------------------------------------------------
-- T1. Normaliza nome e email antes de gravar e rejeita emails inválidos.
-- Porquê trigger: um CHECK só aceita ou rejeita, não consegue CORRIGIR o
-- valor (pôr o email em minúsculas, tirar espaços). Mantemos também o
-- CHECK chk_member_email como última defesa, caso o trigger seja desligado.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_member_normalize()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.email     := lower(btrim(NEW.email));
  NEW.full_name := initcap(regexp_replace(btrim(NEW.full_name), '\s+', ' ', 'g'));

  IF NEW.email !~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$' THEN
    RAISE EXCEPTION 'Email inválido: "%"', NEW.email
      USING HINT = 'Formato esperado: nome@dominio.pt';
  END IF;
  IF NEW.full_name ~ '[0-9]' THEN
    RAISE EXCEPTION 'O nome não pode ter algarismos: "%"', NEW.full_name;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_member_normalize
BEFORE INSERT OR UPDATE OF email, full_name ON member
FOR EACH ROW EXECUTE FUNCTION fn_member_normalize();

-- ---------------------------------------------------------------------
-- T2. Regras de reserva, verificadas quando uma reserva fica ativa
--     (INSERT, ou reativação de uma reserva cancelada):
--       a) o sócio tem de estar ativo;
--       b) a aula ainda não pode ter começado;
--       c) planos sem acesso a todos os clubes só reservam no clube-base;
--       d) não pode passar o limite semanal de aulas do plano.
-- Porquê trigger: todas as regras dependem de OUTRAS tabelas (member,
-- membership_plan, class_session, room) e do relógio (now()). Um CHECK só
-- pode olhar para a própria linha e tem de ser determinístico.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_booking_validate()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_status     TEXT;
  v_home_club  INTEGER;
  v_all_clubs  BOOLEAN;
  v_limit      INTEGER;
  v_starts     TIMESTAMPTZ;
  v_club       INTEGER;
  v_week_count INTEGER;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.session_id <> OLD.session_id OR NEW.member_id <> OLD.member_id THEN
      RAISE EXCEPTION 'Não é possível mudar a sessão ou o sócio de uma reserva; cancele e reserve de novo';
    END IF;
    -- Só valida quando uma reserva cancelada volta a ficar ativa.
    IF NOT (OLD.status = 'cancelled' AND NEW.status = 'booked') THEN
      RETURN NEW;
    END IF;
  END IF;

  -- FOR UPDATE no sócio: duas reservas simultâneas do mesmo sócio ficam em
  -- fila. Sem isto, as duas podiam contar "1 aula esta semana" e passar o
  -- limite (write skew).
  SELECT m.status, m.home_club_id, p.all_clubs, p.max_classes_per_week
  INTO v_status, v_home_club, v_all_clubs, v_limit
  FROM member m JOIN membership_plan p ON p.plan_id = m.plan_id
  WHERE m.member_id = NEW.member_id
  FOR UPDATE OF m;

  IF v_status <> 'active' THEN
    RAISE EXCEPTION 'O sócio % não está ativo (estado: %)', NEW.member_id, v_status;
  END IF;

  SELECT cs.starts_at, r.club_id INTO v_starts, v_club
  FROM class_session cs JOIN room r ON r.room_id = cs.room_id
  WHERE cs.session_id = NEW.session_id;

  IF v_starts <= now() THEN
    RAISE EXCEPTION 'A sessão % já começou (%)', NEW.session_id, v_starts;
  END IF;

  IF NOT v_all_clubs AND v_club <> v_home_club THEN
    RAISE EXCEPTION 'O plano do sócio % só permite aulas no clube %', NEW.member_id, v_home_club;
  END IF;

  SELECT count(*) INTO v_week_count
  FROM booking b JOIN class_session cs ON cs.session_id = b.session_id
  WHERE b.member_id = NEW.member_id
    AND b.status <> 'cancelled'
    AND b.booking_id IS DISTINCT FROM NEW.booking_id
    AND date_trunc('week', cs.starts_at) = date_trunc('week', v_starts);

  IF v_week_count >= v_limit THEN
    RAISE EXCEPTION 'Limite semanal do plano atingido (% aulas)', v_limit
      USING HINT = 'Mude para um plano superior com pr_change_plan().';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_booking_validate
BEFORE INSERT OR UPDATE ON booking
FOR EACH ROW EXECUTE FUNCTION fn_booking_validate();

-- ---------------------------------------------------------------------
-- T3. Mantém class_session.booked_count igual ao número de reservas ativas.
-- Porquê guardar um valor derivado (desnormalização deliberada): a lista
-- de aulas com lugares livres é a consulta mais frequente da app, e assim
-- não precisa de contar reservas. O UPDATE ao contador também BLOQUEIA a
-- linha da sessão, por isso duas pessoas a reservar o último lugar ficam
-- em fila e o CHECK chk_session_not_overbooked rejeita a segunda.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_booking_counter()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_old INTEGER := 0;
  v_new INTEGER := 0;
BEGIN
  IF TG_OP IN ('UPDATE','DELETE') AND OLD.status <> 'cancelled' THEN v_old := 1; END IF;
  IF TG_OP IN ('INSERT','UPDATE') AND NEW.status <> 'cancelled' THEN v_new := 1; END IF;

  IF v_new - v_old <> 0 THEN
    UPDATE class_session
    SET booked_count = booked_count + (v_new - v_old)
    WHERE session_id = COALESCE(NEW.session_id, OLD.session_id);
  END IF;
  RETURN NULL;   -- AFTER: o valor de retorno é ignorado
END;
$$;

CREATE TRIGGER trg_booking_counter
AFTER INSERT OR UPDATE OF status OR DELETE ON booking
FOR EACH ROW EXECUTE FUNCTION fn_booking_counter();

-- ---------------------------------------------------------------------
-- T4. Auditoria genérica: regista INSERT, UPDATE e DELETE com TG_OP,
--     valores antigos e novos (JSONB), utilizador e hora.
-- SECURITY DEFINER: a função corre com os privilégios do dono, por isso
-- gym_app consegue escrever no log sem ter acesso direto à audit_log
-- (não pode apagar o rasto). Por isso usamos session_user, que é quem
-- está realmente ligado (current_user aqui seria o dono da função).
-- Porquê trigger: um CHECK não escreve noutras tabelas, e a auditoria tem
-- de acontecer seja qual for o caminho (app, psql, procedimento).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_audit()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = gym, pg_temp AS $$
DECLARE
  v_old JSONB := CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) END;
  v_new JSONB := CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN to_jsonb(NEW) END;
BEGIN
  IF TG_OP = 'UPDATE' AND v_old = v_new THEN
    RETURN NULL;                       -- nada mudou, nada a registar
  END IF;

  INSERT INTO audit_log (table_name, operation, row_pk, old_row, new_row, changed_by, changed_at)
  VALUES (TG_TABLE_NAME, TG_OP,
          COALESCE(v_new, v_old) ->> TG_ARGV[0],
          v_old, v_new, session_user, clock_timestamp());
  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_audit_member
AFTER INSERT OR UPDATE OR DELETE ON member
FOR EACH ROW EXECUTE FUNCTION fn_audit('member_id');

CREATE TRIGGER trg_audit_payment
AFTER INSERT OR UPDATE OR DELETE ON payment
FOR EACH ROW EXECUTE FUNCTION fn_audit('payment_id');

-- ---------------------------------------------------------------------
-- T5. INSTEAD OF na view v_member_plan: a receção muda o plano pelo NOME
--     (UPDATE v_member_plan SET plan_name = 'Premium' ...). A view tem um
--     JOIN, por isso o PostgreSQL não a consegue atualizar sozinho.
--     Reutiliza pr_change_plan, para cobrar a diferença como sempre.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_member_plan_update()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_charged NUMERIC;   -- recebe o valor INOUT de pr_change_plan
BEGIN
  IF NEW.member_id <> OLD.member_id OR NEW.monthly_fee <> OLD.monthly_fee
     OR NEW.status <> OLD.status THEN
    RAISE EXCEPTION 'Na view v_member_plan só se podem alterar nome, email e plano';
  END IF;

  IF NEW.full_name <> OLD.full_name OR NEW.email <> OLD.email THEN
    UPDATE member SET full_name = NEW.full_name, email = NEW.email
    WHERE member_id = OLD.member_id;
  END IF;

  IF NEW.plan_name <> OLD.plan_name THEN
    CALL pr_change_plan(OLD.member_id, NEW.plan_name, v_charged);
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_member_plan_update
INSTEAD OF UPDATE ON v_member_plan
FOR EACH ROW EXECUTE FUNCTION fn_member_plan_update();

-- ---------------------------------------------------------------------
-- T6. Lotação: depois de cada INSERT em checkin (seja 1 linha ou 1000),
--     verifica uma única vez, com a transition table new_rows, se algum
--     clube passou a lotação ou se algum sócio ficou com duas entradas
--     abertas. Se sim, o INSERT inteiro é anulado.
-- Porquê trigger por instrução: os carregamentos em lote (torniquetes
-- offline que sincronizam) fazem uma verificação em vez de mil.
-- Porquê não CHECK: depende da soma de outras linhas da tabela.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_checkin_capacity()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_club   TEXT;
  v_member INTEGER;
BEGIN
  SELECT c.name INTO v_club
  FROM club c
  WHERE c.club_id IN (SELECT DISTINCT club_id FROM new_rows WHERE checked_out_at IS NULL)
    AND fn_club_occupancy(c.club_id) > c.max_occupancy
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'Lotação máxima ultrapassada no clube %', v_club;
  END IF;

  SELECT ch.member_id INTO v_member
  FROM checkin ch
  WHERE ch.checked_out_at IS NULL
    AND ch.member_id IN (SELECT member_id FROM new_rows)
  GROUP BY ch.member_id
  HAVING count(*) > 1
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'O sócio % já está dentro de um clube (falta registar a saída)', v_member;
  END IF;

  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_checkin_capacity
AFTER INSERT ON checkin
REFERENCING NEW TABLE AS new_rows
FOR EACH STATEMENT EXECUTE FUNCTION fn_checkin_capacity();
