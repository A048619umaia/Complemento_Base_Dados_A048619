-- =====================================================================
-- FitChain | 07_transactions.sql
-- Transações de negócio (D1), atomicidade, SAVEPOINT (D2) e nível de
-- isolamento (D4). O cenário de concorrência (D3) está em concurrency/.
--
-- Este ficheiro corre do princípio ao fim sem erros: os casos que FALHAM
-- de propósito estão dentro de blocos DO com EXCEPTION, que verificam que
-- nada ficou alterado. No fim há uma versão "manual" para a demo ao vivo.
-- =====================================================================
SET search_path = gym;

-- ---------------------------------------------------------------------
-- D4. Nível de isolamento da aplicação: READ COMMITTED (o padrão).
--   * As operações críticas não dependem de ler e voltar a escrever o
--     mesmo valor: usam UPDATE relativo (balance = balance - x) ou
--     bloqueiam a linha primeiro (SELECT ... FOR UPDATE no sócio).
--   * O último lugar de uma aula é protegido pelo bloqueio de linha do
--     UPDATE ao contador + CHECK, que funciona em READ COMMITTED.
--   * REPEATABLE READ / SERIALIZABLE obrigariam a app a repetir
--     transações após "could not serialize access", sem ganho real aqui.
--   * Os relatórios do analista são uma só query (snapshot consistente).
-- ---------------------------------------------------------------------
SHOW default_transaction_isolation;

-- Sócio usado nas demonstrações: um sócio ativo do plano Basic.
SELECT member_id AS demo_member
FROM member m JOIN membership_plan p USING (plan_id)
WHERE m.status = 'active' AND p.name = 'Basic'
ORDER BY member_id LIMIT 1 \gset
\echo 'Socio de demonstracao:' :demo_member

-- =====================================================================
-- D1 (a) Operação "mudar de plano": UPDATE member (plano), UPDATE member
--        (saldo) e INSERT payment, numa só transação.
-- =====================================================================

-- Caminho feliz: carrega 50 € de saldo e sobe para Standard.
BEGIN;
  UPDATE member SET balance = balance + 50 WHERE member_id = :demo_member;
  INSERT INTO payment (member_id, amount, kind) VALUES (:demo_member, 50, 'top_up');
  CALL pr_change_plan(:demo_member, 'Standard');
COMMIT;

SELECT m.member_id, p.name AS plan, m.balance
FROM member m JOIN membership_plan p USING (plan_id)
WHERE m.member_id = :demo_member;

-- Teste de ATOMICIDADE: põe o saldo a 0 e tenta subir para Premium.
-- O passo 1 (mudar o plano) funciona; o passo 2 (descontar o saldo)
-- viola chk_member_balance. Tudo tem de voltar atrás, incluindo o plano.
UPDATE member SET balance = 0 WHERE member_id = :demo_member;

-- Passa o id para dentro do bloco DO (os blocos DO não veem variáveis do psql).
SET fitchain.demo_member = :demo_member;

DO $$
DECLARE
  v_member   INTEGER := current_setting('fitchain.demo_member')::int;
  v_plan_bef INTEGER; v_plan_aft INTEGER;
  v_pay_bef  INTEGER; v_pay_aft  INTEGER;
  v_charged  NUMERIC;   -- recebe o parâmetro INOUT do procedimento
BEGIN
  SELECT plan_id INTO v_plan_bef FROM gym.member WHERE member_id = v_member;
  SELECT count(*) INTO v_pay_bef FROM gym.payment WHERE member_id = v_member;

  BEGIN
    CALL gym.pr_change_plan(v_member, 'Premium', v_charged);
    RAISE EXCEPTION 'TESTE FALHOU: a subida de plano devia ter falhado';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'Erro esperado no passo 2: %', SQLERRM;
  END;

  SELECT plan_id INTO v_plan_aft FROM gym.member WHERE member_id = v_member;
  SELECT count(*) INTO v_pay_aft FROM gym.payment WHERE member_id = v_member;

  IF v_plan_aft = v_plan_bef AND v_pay_aft = v_pay_bef THEN
    RAISE NOTICE 'ATOMICIDADE OK: plano e pagamentos ficaram iguais (plano %, % pagamentos)',
                 v_plan_aft, v_pay_aft;
  ELSE
    RAISE EXCEPTION 'TESTE FALHOU: a base de dados ficou alterada';
  END IF;
END $$;

-- =====================================================================
-- D1 (b) Operação "cancelar adesão": member + booking + class_session
--        (via trigger) + payment.
-- =====================================================================

-- Sócio com reservas futuras e saldo, para o cancelamento ter efeito visível.
SELECT b.member_id AS cancel_member
FROM booking b JOIN class_session cs USING (session_id) JOIN member m USING (member_id)
WHERE b.status = 'booked' AND cs.starts_at > now() AND m.status = 'active' AND m.balance > 0
GROUP BY b.member_id ORDER BY count(*) DESC, b.member_id LIMIT 1 \gset

\echo 'Antes do cancelamento:'
SELECT m.status, m.balance,
       (SELECT count(*) FROM booking b JOIN class_session cs USING (session_id)
         WHERE b.member_id = m.member_id AND b.status = 'booked' AND cs.starts_at > now()) AS future_bookings
FROM member m WHERE member_id = :cancel_member;

BEGIN;
  CALL pr_cancel_membership(:cancel_member);
COMMIT;

\echo 'Depois do cancelamento:'
SELECT m.status, m.balance,
       (SELECT count(*) FROM booking b JOIN class_session cs USING (session_id)
         WHERE b.member_id = m.member_id AND b.status = 'booked' AND cs.starts_at > now()) AS future_bookings,
       (SELECT amount FROM payment p WHERE p.member_id = m.member_id AND kind = 'refund') AS refund
FROM member m WHERE member_id = :cancel_member;

-- =====================================================================
-- D2. SAVEPOINT: desfazer só uma parte da transação.
-- Cenário: a gerente aplica uma penalização de 5 € a dois sócios que
-- danificaram material. Depois percebe que o segundo não teve culpa e
-- volta atrás só nessa parte; a primeira penalização mantém-se.
-- =====================================================================
SELECT member_id AS m1 FROM member WHERE status = 'active' AND balance >= 5 ORDER BY member_id LIMIT 1 \gset
SELECT member_id AS m2 FROM member WHERE status = 'active' AND balance >= 5 ORDER BY member_id OFFSET 1 LIMIT 1 \gset
SELECT member_id, balance FROM member WHERE member_id IN (:m1, :m2) ORDER BY member_id;

BEGIN;
  UPDATE member SET balance = balance - 5 WHERE member_id = :m1;
  INSERT INTO payment (member_id, amount, kind) VALUES (:m1, 5, 'penalty');

  SAVEPOINT before_second_penalty;

  UPDATE member SET balance = balance - 5 WHERE member_id = :m2;
  INSERT INTO payment (member_id, amount, kind) VALUES (:m2, 5, 'penalty');

  -- Afinal o segundo sócio não teve culpa:
  ROLLBACK TO SAVEPOINT before_second_penalty;
COMMIT;

\echo 'Depois: so o primeiro socio perdeu 5 EUR'
SELECT member_id, balance FROM member WHERE member_id IN (:m1, :m2) ORDER BY member_id;

-- =====================================================================
-- Versão para a DEMO AO VIVO (correr linha a linha no psql; dá erro de
-- propósito, por isso está comentada para o script correr sem erros):
--
--   UPDATE gym.member SET balance = 0 WHERE member_id = <id>;
--   BEGIN;
--   CALL gym.pr_change_plan(<id>, 'Premium');
--     -- ERROR: new row for relation "member" violates check constraint "chk_member_balance"
--   SELECT plan_id FROM gym.member WHERE member_id = <id>;
--     -- ERROR: current transaction is aborted ...   (prompt =!#)
--   COMMIT;            -- responde ROLLBACK
--   SELECT plan_id FROM gym.member WHERE member_id = <id>;   -- plano antigo
-- =====================================================================
