-- =====================================================================
-- FitChain | 03_queries.sql
-- 12 queries que respondem a perguntas reais do negócio (requisito A6).
-- Inclui joins, GROUP BY/HAVING, subqueries, CTEs, uma CTE recursiva
-- (Q6) e uma função de janela (Q8).
-- =====================================================================
SET search_path = gym;

-- Q1. Quantas entradas tem cada clube por hora do dia (média diária)?
--     Serve para decidir horários de abertura e reforço de pessoal.
\echo 'Q1 - Media de entradas por hora do dia, por clube'
SELECT c.name AS club,
       EXTRACT(HOUR FROM ch.checked_in_at)::int AS hour,
       round(count(*)::numeric / count(DISTINCT ch.checked_in_at::date), 1) AS avg_checkins_per_day
FROM checkin ch
JOIN club c ON c.club_id = ch.club_id
GROUP BY c.name, hour
ORDER BY c.name, hour;

-- Q2. Que tipos de aula enchem mais nos últimos 30 dias (taxa de ocupação)?
\echo 'Q2 - Taxa de ocupacao por tipo de aula (ultimos 30 dias)'
SELECT ct.name,
       count(*) AS sessions,
       round(100.0 * sum(cs.booked_count) / sum(cs.capacity), 1) AS fill_rate_pct
FROM class_session cs
JOIN class_type ct ON ct.class_type_id = cs.class_type_id
WHERE cs.starts_at >= now() - INTERVAL '30 days' AND cs.starts_at < now()
GROUP BY ct.name
ORDER BY fill_rate_pct DESC;

-- Q3. Que treinadores têm uma taxa de faltas (no_show) acima de 6%?
\echo 'Q3 - Treinadores com taxa de faltas acima de 6%'
SELECT s.full_name AS trainer,
       count(*) FILTER (WHERE b.status = 'no_show') AS no_shows,
       count(*) AS bookings,
       round(100.0 * count(*) FILTER (WHERE b.status = 'no_show') / count(*), 1) AS no_show_pct
FROM booking b
JOIN class_session cs ON cs.session_id = b.session_id
JOIN staff s          ON s.staff_id    = cs.trainer_id
WHERE cs.starts_at < now()
GROUP BY s.staff_id, s.full_name
HAVING 100.0 * count(*) FILTER (WHERE b.status = 'no_show') / count(*) > 6
ORDER BY no_show_pct DESC;

-- Q4. Risco de abandono: sócios ativos sem entradas nos últimos 21 dias.
\echo 'Q4 - Socios ativos sem visitas ha 21 dias (risco de abandono)'
SELECT m.member_id, m.full_name, m.email,
       (SELECT max(ch.checked_in_at)::date FROM checkin ch
         WHERE ch.member_id = m.member_id) AS last_visit
FROM member m
WHERE m.status = 'active'
  AND NOT EXISTS (SELECT 1 FROM checkin ch
                  WHERE ch.member_id = m.member_id
                    AND ch.checked_in_at >= now() - INTERVAL '21 days')
ORDER BY last_visit NULLS FIRST
LIMIT 20;

-- Q5. Receita por clube e mês, separada por tipo de movimento (CTE).
\echo 'Q5 - Receita por clube e mes'
WITH monthly AS (
  SELECT m.home_club_id, date_trunc('month', p.paid_at)::date AS month, p.kind, p.amount
  FROM payment p JOIN member m ON m.member_id = p.member_id
  WHERE p.kind <> 'refund'
)
SELECT c.name AS club, month,
       sum(amount) FILTER (WHERE kind = 'monthly_fee') AS fees,
       sum(amount) FILTER (WHERE kind <> 'monthly_fee') AS other,
       sum(amount) AS total
FROM monthly JOIN club c ON c.club_id = monthly.home_club_id
GROUP BY c.name, month
ORDER BY c.name, month;

-- Q6. Organigrama: hierarquia completa a partir do diretor (CTE recursiva).
\echo 'Q6 - Hierarquia de funcionarios (CTE recursiva)'
WITH RECURSIVE org AS (
  SELECT staff_id, full_name, role, 1 AS level, full_name::text AS path
  FROM staff WHERE supervisor_id IS NULL
  UNION ALL
  SELECT s.staff_id, s.full_name, s.role, o.level + 1, o.path || ' > ' || s.full_name
  FROM staff s JOIN org o ON s.supervisor_id = o.staff_id
)
SELECT repeat('    ', level - 1) || full_name AS employee, role, level, path
FROM org
ORDER BY path;

-- Q7. Sócios que frequentam mais aulas do que a média do seu próprio plano
--     (subquery correlacionada). Candidatos a subir de plano.
\echo 'Q7 - Socios acima da media de aulas do seu plano'
WITH attended AS (
  SELECT m.member_id, m.full_name, m.plan_id, count(b.booking_id) AS classes
  FROM member m
  LEFT JOIN booking b ON b.member_id = m.member_id AND b.status = 'attended'
  WHERE m.status = 'active'
  GROUP BY m.member_id, m.full_name, m.plan_id
)
SELECT a.full_name, p.name AS plan, a.classes
FROM attended a JOIN membership_plan p ON p.plan_id = a.plan_id
WHERE a.classes > 1.5 * (SELECT avg(a2.classes) FROM attended a2 WHERE a2.plan_id = a.plan_id)
  AND p.name <> 'Premium'
ORDER BY a.classes DESC
LIMIT 15;

-- Q8. Hora de ponta de cada clube (função de janela RANK).
\echo 'Q8 - Hora de ponta por clube'
WITH per_hour AS (
  SELECT club_id, EXTRACT(HOUR FROM checked_in_at)::int AS hour, count(*) AS n
  FROM checkin GROUP BY club_id, hour
), ranked AS (
  SELECT *, rank() OVER (PARTITION BY club_id ORDER BY n DESC) AS rk FROM per_hour
)
SELECT c.name AS club, r.hour, r.n AS checkins
FROM ranked r JOIN club c ON c.club_id = r.club_id
WHERE r.rk = 1
ORDER BY c.name;

-- Q9. Aulas dos próximos 7 dias com 80% ou mais dos lugares ocupados.
\echo 'Q9 - Aulas quase cheias nos proximos 7 dias'
SELECT cs.session_id, ct.name AS class, c.name AS club, cs.starts_at,
       cs.booked_count || '/' || cs.capacity AS spots
FROM class_session cs
JOIN class_type ct ON ct.class_type_id = cs.class_type_id
JOIN room r ON r.room_id = cs.room_id
JOIN club c ON c.club_id = r.club_id
WHERE cs.starts_at BETWEEN now() AND now() + INTERVAL '7 days'
  AND cs.booked_count >= 0.8 * cs.capacity
ORDER BY cs.starts_at;

-- Q10. Semanas em que um sócio fez mais aulas do que o plano permite
--      (dados históricos de antes da regra existir no sistema).
\echo 'Q10 - Semanas acima do limite do plano'
SELECT m.full_name, p.name AS plan, p.max_classes_per_week AS limit_per_week,
       date_trunc('week', cs.starts_at)::date AS week, count(*) AS classes
FROM booking b
JOIN class_session cs   ON cs.session_id = b.session_id
JOIN member m           ON m.member_id   = b.member_id
JOIN membership_plan p  ON p.plan_id     = m.plan_id
WHERE b.status IN ('booked','attended','no_show')
GROUP BY m.member_id, m.full_name, p.name, p.max_classes_per_week, week
HAVING count(*) > p.max_classes_per_week
ORDER BY count(*) - p.max_classes_per_week DESC, week
LIMIT 15;

-- Q11. Retenção por coorte: dos sócios que entraram em cada trimestre,
--      quantos continuam ativos?
\echo 'Q11 - Retencao por trimestre de adesao'
SELECT date_trunc('quarter', joined_on)::date AS cohort,
       count(*) AS joined,
       count(*) FILTER (WHERE status = 'active') AS still_active,
       round(100.0 * count(*) FILTER (WHERE status = 'active') / count(*), 1) AS retention_pct
FROM member
GROUP BY cohort
ORDER BY cohort;

-- Q12. Quantas pessoas estão agora dentro de cada clube, face à lotação máxima?
\echo 'Q12 - Ocupacao atual de cada clube'
SELECT c.name, count(ch.checkin_id) AS inside_now, c.max_occupancy,
       round(100.0 * count(ch.checkin_id) / c.max_occupancy, 1) AS pct
FROM club c
LEFT JOIN checkin ch ON ch.club_id = c.club_id AND ch.checked_out_at IS NULL
GROUP BY c.club_id, c.name, c.max_occupancy
ORDER BY pct DESC;
