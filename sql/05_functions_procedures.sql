-- =====================================================================
-- FitChain | 05_functions_procedures.sql
-- Lógica de negócio em PL/pgSQL (requisitos B1 a B5).
--   Funções:       fn_monthly_fee, fn_available_sessions,
--                  fn_club_occupancy, fn_book_class
--   Procedimentos: pr_change_plan, pr_cancel_membership,
--                  pr_process_no_shows, pr_charge_monthly_fees
-- =====================================================================
SET search_path = gym;

-- ---------------------------------------------------------------------
-- F1. Mensalidade de um sócio com desconto de fidelização.
--     Parâmetros OUT (B2): devolve três valores de uma vez.
--     5% de desconto a partir de 1 ano de casa, 10% a partir de 3 anos.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_monthly_fee(
  IN  p_member_id    INTEGER,
  OUT base_fee       NUMERIC,
  OUT discount_pct   INTEGER,
  OUT final_fee      NUMERIC)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_years  NUMERIC;
  v_status TEXT;
BEGIN
  SELECT p.monthly_fee, m.status,
         EXTRACT(YEAR FROM age(CURRENT_DATE, m.joined_on))
  INTO base_fee, v_status, v_years
  FROM member m JOIN membership_plan p ON p.plan_id = m.plan_id
  WHERE m.member_id = p_member_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sócio % não existe', p_member_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_status = 'cancelled' THEN
    RAISE EXCEPTION 'O sócio % cancelou a adesão e não paga mensalidade', p_member_id;
  END IF;

  discount_pct := CASE WHEN v_years >= 3 THEN 10 WHEN v_years >= 1 THEN 5 ELSE 0 END;
  final_fee    := round(base_fee * (100 - discount_pct) / 100, 2);
END;
$$;

-- ---------------------------------------------------------------------
-- F2. Aulas com lugares livres num clube (RETURNS TABLE, B2).
--     É o que a app mostra na página "Reservar aula".
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_available_sessions(
  p_club_id INTEGER,
  p_from    TIMESTAMPTZ DEFAULT now(),
  p_days    INTEGER     DEFAULT 7)
RETURNS TABLE (session_id INTEGER, class_name VARCHAR, room_name VARCHAR,
               starts_at TIMESTAMPTZ, trainer VARCHAR, free_spots INTEGER)
LANGUAGE plpgsql STABLE AS $$
BEGIN
  IF p_days NOT BETWEEN 1 AND 31 THEN
    RAISE EXCEPTION 'O período tem de ter entre 1 e 31 dias (recebido: %)', p_days;
  END IF;

  RETURN QUERY
  SELECT cs.session_id, ct.name, r.name, cs.starts_at, s.full_name,
         cs.capacity - cs.booked_count
  FROM class_session cs
  JOIN class_type ct ON ct.class_type_id = cs.class_type_id
  JOIN room r        ON r.room_id = cs.room_id
  JOIN staff s       ON s.staff_id = cs.trainer_id
  WHERE r.club_id = p_club_id
    AND cs.starts_at >= p_from
    AND cs.starts_at <  p_from + p_days * INTERVAL '1 day'
    AND cs.booked_count < cs.capacity
  ORDER BY cs.starts_at, ct.name;
END;
$$;

-- ---------------------------------------------------------------------
-- F3. Quantas pessoas estão agora dentro de um clube.
--     Usada pelo trigger de lotação (06) e pelo ecrã da receção.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_club_occupancy(p_club_id INTEGER)
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
  SELECT count(*)::int FROM checkin
  WHERE club_id = p_club_id AND checked_out_at IS NULL;
$$;

-- ---------------------------------------------------------------------
-- F4. Reservar uma aula. Devolve o booking_id.
--     As regras (sócio ativo, limite semanal, acesso ao clube) estão no
--     trigger BEFORE de booking; a lotação está no CHECK de class_session.
--     Aqui tratamos dois erros concretos (B4):
--       unique_violation -> o sócio já tinha esta reserva: se estava
--                           cancelada, reativa-a em vez de falhar;
--       check_violation  -> a aula está cheia: mensagem clara para a app.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_book_class(p_member_id INTEGER, p_session_id INTEGER)
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
  v_booking_id INTEGER;
  v_status     TEXT;
  v_constraint TEXT;
BEGIN
  -- Bloco exterior: apanha a aula cheia, venha do INSERT ou da reativação.
  BEGIN
    -- Bloco interior: apanha a reserva duplicada.
    BEGIN
      INSERT INTO booking (session_id, member_id)
      VALUES (p_session_id, p_member_id)
      RETURNING booking_id INTO v_booking_id;
    EXCEPTION WHEN unique_violation THEN
      SELECT booking_id, status INTO v_booking_id, v_status
      FROM booking WHERE session_id = p_session_id AND member_id = p_member_id;

      IF v_status <> 'cancelled' THEN
        RAISE EXCEPTION 'O sócio % já tem reserva na sessão % (estado: %)',
                        p_member_id, p_session_id, v_status;
      END IF;
      -- Reativa a reserva cancelada; os triggers voltam a validar e a contar.
      UPDATE booking SET status = 'booked', booked_at = now()
      WHERE booking_id = v_booking_id;
    END;

  EXCEPTION
    WHEN check_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_constraint = 'chk_session_not_overbooked' THEN
        RAISE EXCEPTION 'A sessão % está cheia', p_session_id
          USING HINT = 'Escolha outra sessão em fn_available_sessions().';
      END IF;
      RAISE;   -- outro CHECK: deixa passar o erro original
  END;

  RETURN v_booking_id;
END;
$$;

-- ---------------------------------------------------------------------
-- P1. Mudar de plano (operação de negócio em várias tabelas, D1).
--     Na subida de plano, a diferença proporcional aos dias que faltam no
--     mês é paga com o saldo pré-pago. Se o saldo não chegar, o CHECK
--     chk_member_balance falha e NADA fica alterado (nem o plano).
--     INOUT (B2): devolve o valor cobrado.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE pr_change_plan(
  p_member_id  INTEGER,
  p_new_plan   VARCHAR,
  INOUT p_charged NUMERIC DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
  v_old_fee   NUMERIC;
  v_new_fee   NUMERIC;
  v_new_id    INTEGER;
  v_days_left INTEGER;
  v_days_mon  INTEGER;
BEGIN
  SELECT p.monthly_fee INTO v_old_fee
  FROM member m JOIN membership_plan p ON p.plan_id = m.plan_id
  WHERE m.member_id = p_member_id AND m.status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sócio % não existe ou não está ativo', p_member_id;
  END IF;

  SELECT plan_id, monthly_fee INTO v_new_id, v_new_fee
  FROM membership_plan WHERE name = p_new_plan;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Plano "%" não existe', p_new_plan;
  END IF;

  -- Passo 1: muda o plano.
  UPDATE member SET plan_id = v_new_id WHERE member_id = p_member_id;

  -- Passo 2: cobra a diferença proporcional (só em subidas de plano).
  v_days_mon  := EXTRACT(DAY FROM date_trunc('month', CURRENT_DATE) + INTERVAL '1 month - 1 day');
  v_days_left := v_days_mon - EXTRACT(DAY FROM CURRENT_DATE) + 1;
  p_charged   := round(greatest(v_new_fee - v_old_fee, 0) * v_days_left / v_days_mon, 2);

  IF p_charged > 0 THEN
    UPDATE member SET balance = balance - p_charged   -- pode violar o CHECK
    WHERE member_id = p_member_id;
    INSERT INTO payment (member_id, amount, kind)
    VALUES (p_member_id, p_charged, 'plan_change');
  END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- P2. Cancelar a adesão (D1): altera member, booking (e, pelo trigger,
--     class_session) e payment. Devolve o saldo reembolsado (INOUT).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE pr_cancel_membership(
  p_member_id INTEGER,
  INOUT p_refunded NUMERIC DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
  v_status TEXT;
BEGIN
  -- FOR UPDATE: ninguém mexe no saldo deste sócio enquanto cancelamos.
  SELECT status, balance INTO v_status, p_refunded
  FROM member WHERE member_id = p_member_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sócio % não existe', p_member_id;
  ELSIF v_status = 'cancelled' THEN
    RAISE EXCEPTION 'O sócio % já tinha cancelado a adesão', p_member_id;
  END IF;

  -- Liberta os lugares nas aulas futuras (o trigger atualiza booked_count).
  UPDATE booking b SET status = 'cancelled'
  FROM class_session cs
  WHERE cs.session_id = b.session_id
    AND b.member_id = p_member_id
    AND b.status = 'booked'
    AND cs.starts_at > now();

  -- Devolve o saldo pré-pago.
  IF p_refunded > 0 THEN
    INSERT INTO payment (member_id, amount, kind) VALUES (p_member_id, p_refunded, 'refund');
  END IF;

  UPDATE member SET status = 'cancelled', balance = 0 WHERE member_id = p_member_id;
END;
$$;

-- ---------------------------------------------------------------------
-- P3. Processar faltas (CURSOR EXPLÍCITO, B3).
--     Percorre as reservas 'booked' de aulas que já terminaram:
--       - marca-as como no_show;
--       - desconta 2 € de penalização do saldo, se houver saldo;
--       - suspende quem tiver 3 ou mais faltas nos últimos 30 dias.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE pr_process_no_shows(
  p_until TIMESTAMPTZ DEFAULT now(),
  INOUT p_processed INTEGER DEFAULT 0)
LANGUAGE plpgsql AS $$
DECLARE
  cur_missed CURSOR FOR
    SELECT b.booking_id, b.member_id
    FROM booking b
    JOIN class_session cs ON cs.session_id = b.session_id
    JOIN class_type ct    ON ct.class_type_id = cs.class_type_id
    WHERE b.status = 'booked'
      AND cs.starts_at + ct.duration_min * INTERVAL '1 minute' < p_until
    ORDER BY b.booking_id
    FOR UPDATE OF b;
  v_row       RECORD;
  v_penalty   CONSTANT NUMERIC := 2.00;
  v_no_shows  INTEGER;
BEGIN
  p_processed := 0;
  OPEN cur_missed;
  LOOP
    FETCH cur_missed INTO v_row;
    EXIT WHEN NOT FOUND;

    UPDATE booking SET status = 'no_show' WHERE CURRENT OF cur_missed;

    -- Penalização só se houver saldo (o CHECK não deixa ficar negativo).
    UPDATE member SET balance = balance - v_penalty
    WHERE member_id = v_row.member_id AND balance >= v_penalty;
    IF FOUND THEN
      INSERT INTO payment (member_id, amount, kind)
      VALUES (v_row.member_id, v_penalty, 'penalty');
    END IF;

    SELECT count(*) INTO v_no_shows
    FROM booking b JOIN class_session cs ON cs.session_id = b.session_id
    WHERE b.member_id = v_row.member_id AND b.status = 'no_show'
      AND cs.starts_at >= p_until - INTERVAL '30 days';

    IF v_no_shows >= 3 THEN
      UPDATE member SET status = 'suspended'
      WHERE member_id = v_row.member_id AND status = 'active';
    END IF;

    p_processed := p_processed + 1;
  END LOOP;
  CLOSE cur_missed;

  RAISE NOTICE 'Faltas processadas: %', p_processed;
END;
$$;

-- ---------------------------------------------------------------------
-- P4. Cobrar as mensalidades de um mês (CONTROLO DE TRANSAÇÕES, B5).
--     Faz COMMIT a cada 100 sócios: se o processo falhar a meio, o que já
--     foi cobrado fica gravado, e ao voltar a correr salta quem já pagou
--     (NOT EXISTS + UNIQUE uq_payment_month). Não bloqueia a tabela toda
--     durante muito tempo.
--     Tem de ser chamado FORA de um BEGIN ... COMMIT (CALL direto).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE pr_charge_monthly_fees(p_month DATE DEFAULT CURRENT_DATE)
LANGUAGE plpgsql AS $$
DECLARE
  v_month   DATE := date_trunc('month', p_month)::date;
  v_row     RECORD;
  v_fee     NUMERIC;
  v_count   INTEGER := 0;
  v_total   NUMERIC := 0;
BEGIN
  IF v_month > date_trunc('month', CURRENT_DATE) THEN
    RAISE EXCEPTION 'Não se cobram meses futuros (%)', v_month;
  END IF;

  FOR v_row IN
    SELECT m.member_id FROM member m
    WHERE m.status = 'active'
      AND m.joined_on < v_month + INTERVAL '1 month'
      AND NOT EXISTS (SELECT 1 FROM payment p
                      WHERE p.member_id = m.member_id
                        AND p.kind = 'monthly_fee' AND p.reference_month = v_month)
    ORDER BY m.member_id
  LOOP
    SELECT final_fee INTO v_fee FROM fn_monthly_fee(v_row.member_id);
    INSERT INTO payment (member_id, amount, kind, reference_month)
    VALUES (v_row.member_id, v_fee, 'monthly_fee', v_month);

    v_count := v_count + 1;
    v_total := v_total + v_fee;
    IF v_count % 100 = 0 THEN
      COMMIT;   -- grava o lote e começa uma nova transação
    END IF;
  END LOOP;
  COMMIT;

  RAISE NOTICE 'Mês %: % mensalidades cobradas, total % €', v_month, v_count, v_total;
END;
$$;

-- ---------------------------------------------------------------------
-- Privilégios: só a aplicação executa a lógica de negócio.
-- ---------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION fn_monthly_fee(INTEGER),
                          fn_available_sessions(INTEGER, TIMESTAMPTZ, INTEGER),
                          fn_club_occupancy(INTEGER),
                          fn_book_class(INTEGER, INTEGER)
  TO gym_app;
GRANT EXECUTE ON PROCEDURE pr_change_plan(INTEGER, VARCHAR, NUMERIC),
                           pr_cancel_membership(INTEGER, NUMERIC),
                           pr_process_no_shows(TIMESTAMPTZ, INTEGER),
                           pr_charge_monthly_fees(DATE)
  TO gym_app;
