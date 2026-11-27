-- =====================================================================
-- FitChain | 02_seed.sql
-- Dados realistas gerados com SQL (requisito A5).
-- A tabela checkin fica com cerca de 39 000 linhas (generate_series).
-- Os triggers só são criados em 06, por isso aqui calculamos à mão
-- os dados derivados (booked_count) no fim do ficheiro.
-- =====================================================================
SET search_path = gym;
SELECT setseed(0.42);   -- mesma semente = mesmos dados em todas as execuções

-- ---------- Clubes, planos, tipos de aula ----------
INSERT INTO club (name, city, opened_on, max_occupancy) VALUES
  ('FitChain Boavista',   'Porto',  '2018-03-01', 250),
  ('FitChain Maia',       'Maia',   '2019-09-15', 180),
  ('FitChain Matosinhos', 'Matosinhos', '2021-01-10', 200),
  ('FitChain Gaia',       'Vila Nova de Gaia', '2023-05-20', 150);

INSERT INTO membership_plan (name, monthly_fee, max_classes_per_week, all_clubs) VALUES
  ('Basic',     24.90, 2,  FALSE),
  ('Standard',  34.90, 5,  FALSE),
  ('Premium',   49.90, 14, TRUE);

INSERT INTO class_type (name, duration_min, intensity) VALUES
  ('Spinning', 45, 4), ('Yoga', 60, 2), ('Pilates', 50, 2),
  ('HIIT', 30, 5), ('Body Pump', 55, 4), ('Zumba', 50, 3);

-- ---------- Salas ----------
INSERT INTO room (club_id, name, capacity)
SELECT c.club_id, r.name, r.capacity
FROM club c
CROSS JOIN (VALUES ('Studio A', 25), ('Cycling', 20), ('Studio B', 15)) AS r(name, capacity)
WHERE NOT (c.name = 'FitChain Gaia' AND r.name = 'Studio B');   -- Gaia é mais pequeno: 11 salas

-- ---------- Funcionários (hierarquia: diretor -> gerentes -> equipa) ----------
INSERT INTO staff (full_name, role, club_id, supervisor_id, hired_on)
VALUES ('Helena Ramos', 'director', NULL, NULL, '2017-11-01');

INSERT INTO staff (full_name, role, club_id, supervisor_id, hired_on)
SELECT 'Gerente ' || c.city, 'manager', c.club_id,
       (SELECT staff_id FROM staff WHERE role = 'director'), c.opened_on - 30
FROM club c ORDER BY c.club_id;

INSERT INTO staff (full_name, role, club_id, supervisor_id, hired_on)
SELECT x.prefix || ' ' || c.city || ' ' || n, x.role, c.club_id, m.staff_id,
       c.opened_on + (n * 40)
FROM club c
JOIN staff m ON m.club_id = c.club_id AND m.role = 'manager'
CROSS JOIN (VALUES ('Treinador', 'trainer'), ('Rececionista', 'reception')) AS x(prefix, role)
CROSS JOIN generate_series(1, 2) AS n
WHERE NOT (x.role = 'reception' AND n = 2);   -- 2 treinadores e 1 rececionista por clube

-- ---------- Sócios: 600, nomes combinados a partir de listas ----------
INSERT INTO member (full_name, email, birth_date, home_club_id, plan_id, joined_on, status, balance)
SELECT
  fn || ' ' || ln,
  lower(translate(fn || '.' || ln, 'áéíóúãõçÁÉÍÓÚ', 'aeiouaocAEIOU')) || '.' || i || '@mail.pt',
  DATE '1960-01-01' + (random() * 15000)::int,                      -- 1960 a ~2001
  1 + (i % 4),
  CASE WHEN r < 0.45 THEN 1 WHEN r < 0.85 THEN 2 ELSE 3 END,
  CURRENT_DATE - (30 + random() * 1200)::int,
  CASE WHEN i % 25 = 0 THEN 'cancelled' WHEN i % 40 = 0 THEN 'suspended' ELSE 'active' END,
  round((random() * 40)::numeric, 2)
FROM (
  SELECT i, random() AS r,
         (ARRAY['Ana','João','Maria','Pedro','Inês','Tiago','Beatriz','Rui','Sofia','Miguel',
                'Carla','Nuno','Rita','André','Marta','Diogo','Joana','Luís','Catarina','Bruno'])[1 + (i * 7) % 20] AS fn,
         (ARRAY['Silva','Santos','Ferreira','Pereira','Oliveira','Costa','Rodrigues','Martins',
                'Sousa','Fernandes','Gonçalves','Gomes','Lopes','Marques','Almeida'])[1 + (i * 11) % 15] AS ln
  FROM generate_series(1, 600) AS i
) s;

-- ---------- Sessões: 4 horários/dia, 8 semanas para trás e 2 para a frente ----------
INSERT INTO class_session (class_type_id, room_id, trainer_id, starts_at, capacity)
SELECT
  CASE WHEN r.name = 'Cycling' THEN 1                                  -- Spinning
       ELSE 2 + abs((d + h + r.room_id) % 5) END,                      -- outra aula
  r.room_id,
  (SELECT s.staff_id FROM staff s
    WHERE s.club_id = r.club_id AND s.role = 'trainer'
    ORDER BY s.staff_id OFFSET abs((d + h) % 2) LIMIT 1),
  date_trunc('day', now()) + d * INTERVAL '1 day' + h * INTERVAL '1 hour',
  r.capacity
FROM room r
CROSS JOIN generate_series(-56, 14) AS d
CROSS JOIN (VALUES (8), (12), (18), (20)) AS hrs(h);

-- ---------- Reservas: 0 a 8 sócios aleatórios do clube da sala ----------
INSERT INTO booking (session_id, member_id, booked_at, status)
SELECT cs.session_id, m.member_id,
       cs.starts_at - (1 + random() * 72) * INTERVAL '1 hour',
       CASE WHEN cs.starts_at > now() THEN 'booked'
            WHEN random() < 0.85 THEN 'attended'
            WHEN random() < 0.65 THEN 'no_show'
            ELSE 'cancelled' END
FROM class_session cs
JOIN room r ON r.room_id = cs.room_id
CROSS JOIN LATERAL (
  SELECT mm.member_id
  FROM member mm
  WHERE mm.home_club_id = r.club_id
    AND mm.status = 'active'
    AND mm.joined_on <= cs.starts_at::date
  ORDER BY random() + cs.session_id * 0          -- força a reavaliar por sessão
  -- Aulas das 18h são as mais procuradas e podem encher.
  LIMIT CASE WHEN EXTRACT(HOUR FROM cs.starts_at) = 18
             THEN LEAST(cs.capacity, (random() * (cs.capacity + 5))::int)
             ELSE (random() * 8)::int END
) m;

-- Dado derivado: lugares ocupados por sessão (canceladas não contam).
UPDATE class_session cs
SET booked_count = sub.n
FROM (SELECT session_id, count(*) AS n
      FROM booking WHERE status <> 'cancelled'
      GROUP BY session_id) sub
WHERE sub.session_id = cs.session_id;

-- ---------- Pagamentos ----------
-- Mensalidades dos últimos 4 meses para sócios ativos que já eram sócios nesse mês.
INSERT INTO payment (member_id, amount, kind, reference_month, paid_at)
SELECT m.member_id, p.monthly_fee, 'monthly_fee', mon::date, mon + INTERVAL '2 days'
FROM member m
JOIN membership_plan p ON p.plan_id = m.plan_id
CROSS JOIN generate_series(date_trunc('month', now()) - INTERVAL '3 months',
                           date_trunc('month', now()), INTERVAL '1 month') AS mon
WHERE m.status = 'active' AND m.joined_on <= mon::date + 27;

-- Carregamentos de saldo ocasionais.
INSERT INTO payment (member_id, amount, kind, paid_at)
SELECT member_id, (ARRAY[10, 20, 50])[1 + (random() * 2)::int],
       'top_up', now() - random() * INTERVAL '90 days'
FROM member
WHERE random() < 0.3;

-- Penalizações: 2 € por cada falta (no_show).
INSERT INTO payment (member_id, amount, kind, paid_at)
SELECT b.member_id, 2.00, 'penalty', cs.starts_at + INTERVAL '1 day'
FROM booking b JOIN class_session cs ON cs.session_id = b.session_id
WHERE b.status = 'no_show';

-- ---------- Check-ins: ~39 000 entradas nos últimos 120 dias ----------
INSERT INTO checkin (member_id, club_id, checked_in_at, checked_out_at)
SELECT member_id, club_id, t_in, t_in + (30 + random() * 120) * INTERVAL '1 minute'
FROM (
  SELECT m.member_id,
         -- Sócios Premium vão a outros clubes em 20% das visitas.
         CASE WHEN m.plan_id = 3 AND random() < 0.2 THEN 1 + (random() * 3)::int
              ELSE m.home_club_id END AS club_id,
         date_trunc('day', now()) - (1 + (random() * 119)::int) * INTERVAL '1 day'
           -- Horas com picos de manhã cedo e ao fim do dia.
           + (CASE WHEN random() < 0.35 THEN 7 + random() * 2
                   WHEN random() < 0.6  THEN 18 + random() * 3
                   ELSE 9 + random() * 13 END) * INTERVAL '1 hour' AS t_in
  FROM generate_series(1, 40000) AS g
  JOIN member m ON m.member_id = 1 + ((g * 7919) % 600)   -- distribui pelos 600 sócios
  WHERE m.status <> 'cancelled' OR g % 3 = 0
) x
-- Cerca de 8% dos sócios deixou de aparecer há quase um mês (para a Q4).
WHERE NOT (member_id % 12 = 5 AND t_in > now() - INTERVAL '25 days');

-- Algumas pessoas estão neste momento dentro dos clubes (sem saída registada).
INSERT INTO checkin (member_id, club_id, checked_in_at)
SELECT member_id, home_club_id, now() - (random() * 90) * INTERVAL '1 minute'
FROM member
WHERE status = 'active' AND member_id % 13 = 0;

ANALYZE;
