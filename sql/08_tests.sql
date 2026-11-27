-- =====================================================================
-- FitChain | 08_tests.sql
-- Testes positivos e negativos (requisito C2, e também B, A4).
-- Cada teste escreve "PASS ..." como NOTICE. Se algum falhar, o script
-- pára com "FAIL ...". Tudo corre dentro de BEGIN ... ROLLBACK, por isso
-- os dados ficam iguais (exceto o último teste, que precisa de COMMIT).
-- =====================================================================
SET search_path = gym;
\set ON_ERROR_STOP on

-- Funções auxiliares temporárias (só existem nesta sessão).
CREATE FUNCTION pg_temp.expect_error(p_test TEXT, p_sql TEXT, p_msg_like TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE p_msg_like THEN
      RAISE NOTICE 'PASS (rejeitado) %: %', p_test, SQLERRM;
      RETURN;
    END IF;
    RAISE EXCEPTION 'FAIL %: erro inesperado: %', p_test, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL %: devia ter sido rejeitado', p_test;
END $$;

CREATE FUNCTION pg_temp.check(p_test TEXT, p_ok BOOLEAN)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS TRUE THEN RAISE NOTICE 'PASS %', p_test;
  ELSE RAISE EXCEPTION 'FAIL %', p_test; END IF;
END $$;

BEGIN;

-- ---------------------------------------------------------------------
-- Dados de teste: dois sócios novos e sessões da próxima semana.
-- ---------------------------------------------------------------------
INSERT INTO member (full_name, email, birth_date, home_club_id, plan_id, status, balance)
VALUES ('  joana    teste ', '  JOANA.Teste@Mail.PT ', '1995-05-05', 1,
        (SELECT plan_id FROM membership_plan WHERE name = 'Basic'), 'active', 0)
RETURNING member_id AS basic_id \gset

INSERT INTO member (full_name, email, birth_date, home_club_id, plan_id, status, balance)
VALUES ('Paulo Premium', 'paulo.premium@mail.pt', '1988-02-10', 1,
        (SELECT plan_id FROM membership_plan WHERE name = 'Premium'), 'active', 100)
RETURNING member_id AS premium_id \gset

CREATE TEMP VIEW next_week_club1 AS
SELECT cs.session_id, cs.starts_at
FROM class_session cs JOIN room r USING (room_id)
WHERE r.club_id = 1
  AND cs.starts_at >= date_trunc('week', now()) + INTERVAL '7 days'
  AND cs.starts_at <  date_trunc('week', now()) + INTERVAL '14 days'
  AND cs.booked_count < cs.capacity - 1;

SELECT session_id AS s1 FROM next_week_club1 ORDER BY starts_at LIMIT 1 \gset
SELECT session_id AS s2 FROM next_week_club1 ORDER BY starts_at OFFSET 1 LIMIT 1 \gset
SELECT session_id AS s3 FROM next_week_club1 ORDER BY starts_at OFFSET 2 LIMIT 1 \gset
SELECT session_id AS s4 FROM next_week_club1 ORDER BY starts_at OFFSET 3 LIMIT 1 \gset
SELECT cs.session_id AS s_other_club FROM class_session cs JOIN room r USING (room_id)
WHERE r.club_id = 2 AND cs.starts_at > now() + INTERVAL '7 days' AND cs.booked_count < cs.capacity
ORDER BY cs.starts_at LIMIT 1 \gset
SELECT session_id AS s_past FROM class_session WHERE starts_at < now() - INTERVAL '1 day'
ORDER BY starts_at DESC LIMIT 1 \gset

\echo '========== T1: normalizacao de member (BEFORE) =========='
SELECT pg_temp.check('T1+ email em minusculas e sem espacos',
  (SELECT email = 'joana.teste@mail.pt' FROM member WHERE member_id = :basic_id));
SELECT pg_temp.check('T1+ nome com espacos corrigidos e maiusculas',
  (SELECT full_name = 'Joana Teste' FROM member WHERE member_id = :basic_id));
SELECT pg_temp.expect_error('T1- email sem @',
  $$INSERT INTO gym.member (full_name, email, birth_date, home_club_id, plan_id)
    VALUES ('Rui Sem Arroba', 'rui.mail.pt', '1990-01-01', 1, 1)$$, '%Email inválido%');
SELECT pg_temp.expect_error('T1- nome com algarismos',
  $$UPDATE gym.member SET full_name = 'R2D2' WHERE member_id = $$ || :basic_id, '%algarismos%');
SELECT pg_temp.expect_error('CHECK idade minima de 16 anos',
  $$INSERT INTO gym.member (full_name, email, birth_date, home_club_id, plan_id)
    VALUES ('Crianca Teste', 'crianca@mail.pt', CURRENT_DATE - INTERVAL '12 years', 1, 1)$$,
  '%chk_member_min_age%');

\echo '========== T2: validacao de reservas (BEFORE) + F4 fn_book_class =========='
SELECT fn_book_class(:basic_id, :s1) AS b1 \gset
SELECT fn_book_class(:basic_id, :s2) AS b2 \gset
SELECT pg_temp.check('T2+ duas reservas aceites (limite do Basic = 2)',
  (SELECT count(*) = 2 FROM booking WHERE member_id = :basic_id AND status = 'booked'));
SELECT pg_temp.expect_error('T2- terceira aula na mesma semana',
  format('SELECT gym.fn_book_class(%s, %s)', :basic_id, :s3), '%Limite semanal%');
UPDATE booking SET status = 'cancelled' WHERE booking_id = :b2;   -- para o teste de reativação (F4)
SELECT pg_temp.expect_error('T2- plano Basic noutro clube',
  format('SELECT gym.fn_book_class(%s, %s)', :basic_id, :s_other_club), '%só permite aulas no clube%');
SELECT pg_temp.expect_error('T2- sessao que ja comecou',
  format('SELECT gym.fn_book_class(%s, %s)', :premium_id, :s_past), '%já começou%');
UPDATE member SET status = 'suspended' WHERE member_id = :premium_id;
SELECT pg_temp.expect_error('T2- socio suspenso',
  format('SELECT gym.fn_book_class(%s, %s)', :premium_id, :s1), '%não está ativo%');
UPDATE member SET status = 'active' WHERE member_id = :premium_id;
SELECT pg_temp.expect_error('T2- mudar a sessao de uma reserva',
  format('UPDATE gym.booking SET session_id = %s WHERE booking_id = %s', :s3, :b1), '%Não é possível mudar%');

\echo '========== F4: tratamento de excecoes em fn_book_class =========='
SELECT pg_temp.check('F4+ reserva cancelada e reativada devolve o mesmo id',
  (SELECT fn_book_class(:basic_id, :s2) = :b2));
SELECT fn_book_class(:premium_id, :s1) AS b_dup \gset
SELECT pg_temp.expect_error('F4- reserva duplicada (unique_violation tratada)',
  format('SELECT gym.fn_book_class(%s, %s)', :premium_id, :s1), '%já tem reserva%');

\echo '========== T3: contador booked_count (AFTER, dado derivado) =========='
SELECT booked_count AS before_count FROM class_session WHERE session_id = :s4 \gset
SELECT fn_book_class(:premium_id, :s4) AS b4 \gset
SELECT pg_temp.check('T3+ reservar soma 1 ao contador',
  (SELECT booked_count = :before_count + 1 FROM class_session WHERE session_id = :s4));
UPDATE booking SET status = 'cancelled' WHERE booking_id = :b4;
SELECT pg_temp.check('T3+ cancelar tira 1 ao contador',
  (SELECT booked_count = :before_count FROM class_session WHERE session_id = :s4));
SELECT pg_temp.check('T3+ contador igual as reservas ativas em todas as sessoes',
  NOT EXISTS (SELECT 1 FROM class_session cs
              WHERE cs.booked_count <> (SELECT count(*) FROM booking b
                                        WHERE b.session_id = cs.session_id AND b.status <> 'cancelled')));
-- Enche a sessão s4 e tenta reservar mais um lugar.
UPDATE class_session SET capacity = booked_count WHERE session_id = :s4;
SELECT pg_temp.expect_error('T3- reservar numa aula cheia',
  format('SELECT gym.fn_book_class(%s, %s)', :premium_id, :s4), '%está cheia%');

\echo '========== T4: auditoria (AFTER) =========='
UPDATE member SET balance = balance + 10 WHERE member_id = :premium_id;
SELECT pg_temp.check('T4+ UPDATE registado com valores antigo e novo',
  (SELECT (old_row->>'balance')::numeric = 100 AND (new_row->>'balance')::numeric = 110
          AND changed_by = session_user
   FROM audit_log WHERE table_name = 'member' AND operation = 'UPDATE'
     AND row_pk = :'premium_id' ORDER BY audit_id DESC LIMIT 1));
INSERT INTO payment (member_id, amount, kind) VALUES (:premium_id, 10, 'top_up')
RETURNING payment_id AS pay_id \gset
DELETE FROM payment WHERE payment_id = :pay_id;
SELECT pg_temp.check('T4+ INSERT e DELETE em payment registados',
  (SELECT count(*) = 2 FROM audit_log WHERE table_name = 'payment' AND row_pk = :'pay_id'
     AND operation IN ('INSERT','DELETE')));
SELECT count(*) AS audit_before FROM audit_log \gset
UPDATE member SET balance = balance WHERE member_id = :premium_id;
SELECT pg_temp.check('T4+ UPDATE sem alteracoes nao gera registo',
  (SELECT count(*) = :audit_before FROM audit_log));

\echo '========== T5: INSTEAD OF na view v_member_plan =========='
SELECT balance AS prem_balance FROM member WHERE member_id = :premium_id \gset
UPDATE v_member_plan SET plan_name = 'Standard' WHERE member_id = :premium_id;
SELECT pg_temp.check('T5+ plano mudado pela view (descer de plano nao cobra)',
  (SELECT plan_name = 'Standard' FROM v_member_plan WHERE member_id = :premium_id)
  AND (SELECT balance = :prem_balance FROM member WHERE member_id = :premium_id));
SELECT pg_temp.expect_error('T5- alterar a mensalidade pela view',
  format('UPDATE gym.v_member_plan SET monthly_fee = 1 WHERE member_id = %s', :basic_id), '%só se podem alterar%');
SELECT pg_temp.expect_error('T5- plano que nao existe',
  format('UPDATE gym.v_member_plan SET plan_name = %L WHERE member_id = %s', 'Gold', :basic_id), '%não existe%');
SELECT pg_temp.expect_error('T5- subir de plano sem saldo',
  format('UPDATE gym.v_member_plan SET plan_name = %L WHERE member_id = %s', 'Standard', :basic_id), '%chk_member_balance%');

\echo '========== T6: lotacao em checkin (por instrucao, transition table) =========='
SELECT fn_club_occupancy(4) AS occ_before \gset
INSERT INTO checkin (member_id, club_id, checked_in_at) VALUES (:basic_id, 4, now());
SELECT pg_temp.check('T6+ entrada valida aceite (F3 conta mais 1)',
  fn_club_occupancy(4) = :occ_before + 1);
SELECT pg_temp.expect_error('T6- mesmo socio entra duas vezes',
  format('INSERT INTO gym.checkin (member_id, club_id, checked_in_at) VALUES (%s, 1, now())', :basic_id),
  '%já está dentro%');
SELECT pg_temp.expect_error('T6- carregamento em lote acima da lotacao de Gaia (150)',
  $$INSERT INTO gym.checkin (member_id, club_id, checked_in_at)
    SELECT m.member_id, 4, now() FROM gym.member m
    WHERE NOT EXISTS (SELECT 1 FROM gym.checkin c WHERE c.member_id = m.member_id AND c.checked_out_at IS NULL)
    LIMIT 200$$, '%Lotação máxima%');

\echo '========== B: outras funcoes e procedimentos =========='
SELECT m.member_id AS veteran FROM member m
WHERE m.status = 'active' AND m.joined_on <= CURRENT_DATE - INTERVAL '3 years' LIMIT 1 \gset
SELECT pg_temp.check('F1+ desconto de 10% para socios com 3 ou mais anos',
  (SELECT discount_pct = 10 AND final_fee = round(base_fee * 0.9, 2) FROM fn_monthly_fee(:veteran)));
SELECT pg_temp.expect_error('F1- socio inexistente', 'SELECT * FROM gym.fn_monthly_fee(999999)', '%não existe%');
SELECT pg_temp.check('F2+ fn_available_sessions devolve aulas com lugares',
  (SELECT count(*) > 0 AND bool_and(free_spots > 0) FROM fn_available_sessions(1)));
SELECT pg_temp.expect_error('F2- periodo invalido', 'SELECT * FROM gym.fn_available_sessions(1, now(), 0)', '%entre 1 e 31%');
SELECT pg_temp.expect_error('P1- procedimento com socio inexistente',
  $$CALL gym.pr_change_plan(999999, 'Premium')$$, '%não existe ou não está ativo%');
SELECT pg_temp.expect_error('P2- cancelar duas vezes',
  format('CALL gym.pr_cancel_membership(%s)',
         (SELECT member_id FROM member WHERE status = 'cancelled' LIMIT 1)), '%já tinha cancelado%');

-- P3 (cursor): simula que já passaram 2 dias, para haver reservas "em falta".
SELECT count(*) AS to_process FROM booking b JOIN class_session cs USING (session_id)
  JOIN class_type ct USING (class_type_id)
WHERE b.status = 'booked' AND cs.starts_at + ct.duration_min * INTERVAL '1 minute' < now() + INTERVAL '2 days' \gset
CALL pr_process_no_shows(now() + INTERVAL '2 days');
SELECT pg_temp.check('P3+ cursor marcou todas as reservas em falta como no_show',
  :to_process > 0 AND NOT EXISTS (
    SELECT 1 FROM booking b JOIN class_session cs USING (session_id) JOIN class_type ct USING (class_type_id)
    WHERE b.status = 'booked' AND cs.starts_at + ct.duration_min * INTERVAL '1 minute' < now() + INTERVAL '2 days'));

\echo '========== A4: roles e privilegios =========='
SET ROLE gym_analyst;
SELECT pg_temp.check('A4+ analista le a view agregada',
  (SELECT count(*) > 0 FROM gym.v_club_daily_stats));
DO $$ BEGIN
  PERFORM 1 FROM gym.member LIMIT 1;
  RAISE EXCEPTION 'FAIL A4- analista conseguiu ler member';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS (rejeitado) A4- analista nao le dados pessoais: %', SQLERRM;
END $$;
RESET ROLE;

SET ROLE gym_app;
SELECT pg_temp.check('A4+ app reserva aulas atraves da funcao',
  (SELECT gym.fn_book_class(:premium_id, :s3) > 0));
DO $$ BEGIN
  DELETE FROM gym.audit_log;
  RAISE EXCEPTION 'FAIL A4- app conseguiu apagar a auditoria';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS (rejeitado) A4- app nao apaga a auditoria: %', SQLERRM;
END $$;
RESET ROLE;

ROLLBACK;   -- todos os testes acima são desfeitos

-- ---------------------------------------------------------------------
-- P4 (COMMIT dentro do procedimento): tem de correr fora de BEGIN.
-- Apaga as mensalidades do mês atual e volta a cobrá-las em lotes de 100.
-- ---------------------------------------------------------------------
\echo '========== P4: cobranca mensal com COMMIT por lotes =========='
DELETE FROM payment
WHERE kind = 'monthly_fee' AND reference_month = date_trunc('month', CURRENT_DATE)::date;
CALL pr_charge_monthly_fees(CURRENT_DATE);
SELECT pg_temp.check('P4+ cada socio ativo tem exatamente uma mensalidade deste mes',
  (SELECT count(*) FROM payment
   WHERE kind = 'monthly_fee' AND reference_month = date_trunc('month', CURRENT_DATE)::date)
  = (SELECT count(*) FROM member
     WHERE status = 'active' AND joined_on < date_trunc('month', CURRENT_DATE) + INTERVAL '1 month'));
CALL pr_charge_monthly_fees(CURRENT_DATE);   -- segunda vez: não cobra nada (0)
SELECT pg_temp.expect_error('P4- dentro de uma transacao aberta',
  'CALL gym.pr_charge_monthly_fees(CURRENT_DATE)', '%invalid transaction termination%');
SELECT pg_temp.expect_error('P4- mes futuro',
  $$CALL gym.pr_charge_monthly_fees((CURRENT_DATE + INTERVAL '2 months')::date)$$, '%meses futuros%');

\echo 'TODOS OS TESTES PASSARAM'
