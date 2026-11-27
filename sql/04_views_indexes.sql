-- =====================================================================
-- FitChain | 04_views_indexes.sql
-- Views (A7), índices justificados com EXPLAIN ANALYZE (A8) e
-- privilégios sobre tabelas e views (A4).
-- =====================================================================
SET search_path = gym;

-- ---------------------------------------------------------------------
-- VIEWS
-- ---------------------------------------------------------------------

-- V1. Estatísticas diárias por clube. Usada pela role de leitura
--     (gym_analyst): só números agregados, nenhum dado pessoal (RGPD).
CREATE VIEW v_club_daily_stats AS
SELECT c.name                                   AS club,
       ch.checked_in_at::date                   AS day,
       count(*)                                 AS checkins,
       count(DISTINCT ch.member_id)             AS unique_members,
       round(avg(EXTRACT(EPOCH FROM ch.checked_out_at - ch.checked_in_at) / 60)) AS avg_minutes
FROM checkin ch
JOIN club c ON c.club_id = ch.club_id
GROUP BY c.name, ch.checked_in_at::date;

-- V2. Taxa de ocupação das aulas por clube e tipo (também para o analista).
CREATE VIEW v_class_fill_rate AS
SELECT c.name AS club, ct.name AS class_type,
       date_trunc('week', cs.starts_at)::date AS week,
       count(*) AS sessions,
       sum(cs.booked_count) AS booked,
       round(100.0 * sum(cs.booked_count) / sum(cs.capacity), 1) AS fill_rate_pct
FROM class_session cs
JOIN class_type ct ON ct.class_type_id = cs.class_type_id
JOIN room r ON r.room_id = cs.room_id
JOIN club c ON c.club_id = r.club_id
GROUP BY c.name, ct.name, week;

-- V3. Sócio com o nome do plano. Usada pela aplicação (receção) para mudar
--     de plano pelo nome; é atualizável através de um trigger INSTEAD OF (06).
CREATE VIEW v_member_plan AS
SELECT m.member_id, m.full_name, m.email, m.status,
       p.name AS plan_name, p.monthly_fee
FROM member m
JOIN membership_plan p ON p.plan_id = m.plan_id;

-- ---------------------------------------------------------------------
-- ÍNDICES, cada um com o plano ANTES e DEPOIS.
-- (No relatório copiam-se os tempos obtidos; aqui ficam os comandos.)
-- ---------------------------------------------------------------------

-- I1. "Quando foi a última visita deste sócio?" — usada na Q4 (abandono),
--     no balcão da receção e no trigger de validação de reservas.
\echo '--- I1 ANTES: ultima visita de um socio'
EXPLAIN ANALYZE
SELECT max(checked_in_at) FROM checkin WHERE member_id = 245;

CREATE INDEX idx_checkin_member_time ON checkin (member_id, checked_in_at DESC);
ANALYZE checkin;

\echo '--- I1 DEPOIS'
EXPLAIN ANALYZE
SELECT max(checked_in_at) FROM checkin WHERE member_id = 245;
-- Esperado: Seq Scan sobre ~38 000 linhas  ->  Index Only Scan que lê 1 linha.

-- I2. Ocupação atual (Q12): só interessam as entradas sem saída.
--     Índice PARCIAL: pequeno, porque só guarda as poucas linhas abertas.
\echo '--- I2 ANTES: pessoas dentro de um clube agora'
EXPLAIN ANALYZE
SELECT count(*) FROM checkin WHERE club_id = 1 AND checked_out_at IS NULL;

CREATE INDEX idx_checkin_open ON checkin (club_id) WHERE checked_out_at IS NULL;
ANALYZE checkin;

\echo '--- I2 DEPOIS'
EXPLAIN ANALYZE
SELECT count(*) FROM checkin WHERE club_id = 1 AND checked_out_at IS NULL;
-- Esperado: Seq Scan  ->  Index Only Scan ou Bitmap Index Scan no índice parcial.

-- I3. booking.member_id é chave estrangeira sem índice (a UNIQUE começa por
--     session_id). O trigger que valida o limite semanal (06) faz esta pesquisa
--     em cada reserva, e o ON DELETE CASCADE de member também a usa.
\echo '--- I3 ANTES: reservas de um socio numa semana'
EXPLAIN ANALYZE
SELECT count(*) FROM booking b JOIN class_session cs ON cs.session_id = b.session_id
WHERE b.member_id = 245 AND b.status <> 'cancelled'
  AND cs.starts_at >= date_trunc('week', now()) AND cs.starts_at < date_trunc('week', now()) + INTERVAL '7 days';

CREATE INDEX idx_booking_member ON booking (member_id);
ANALYZE booking;

\echo '--- I3 DEPOIS'
EXPLAIN ANALYZE
SELECT count(*) FROM booking b JOIN class_session cs ON cs.session_id = b.session_id
WHERE b.member_id = 245 AND b.status <> 'cancelled'
  AND cs.starts_at >= date_trunc('week', now()) AND cs.starts_at < date_trunc('week', now()) + INTERVAL '7 days';
-- Esperado: percorrer o índice UNIQUE inteiro (ou Seq Scan)  ->  Bitmap Index Scan em idx_booking_member.

-- ---------------------------------------------------------------------
-- PRIVILÉGIOS (least privilege)
-- ---------------------------------------------------------------------

-- Aplicação: lê e escreve nas tabelas de negócio. Não toca na auditoria.
GRANT SELECT, INSERT, UPDATE, DELETE ON
  club, membership_plan, staff, member, room, class_type,
  class_session, booking, payment, checkin
TO gym_app;
GRANT SELECT, UPDATE ON v_member_plan TO gym_app;

-- Analista: só as duas views agregadas. Não vê nomes, emails nem pagamentos.
GRANT SELECT ON v_club_daily_stats, v_class_fill_rate TO gym_analyst;
