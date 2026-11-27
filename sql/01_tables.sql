-- =====================================================================
-- FitChain | 01_tables.sql
-- Tabelas e restrições de integridade (requisitos A2 e A3).
-- 11 tabelas em 3FN. Desnormalização deliberada: class_session.booked_count
-- (ver relatório, secção 2.3), mantida por trigger em 06.
-- =====================================================================
SET search_path = gym;

-- Clubes da cadeia.
CREATE TABLE club (
  club_id        INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name           VARCHAR(80)  NOT NULL UNIQUE,
  city           VARCHAR(60)  NOT NULL,
  opened_on      DATE         NOT NULL,
  max_occupancy  INTEGER      NOT NULL,
  -- Regra de negócio: lotação máxima legal do espaço.
  CONSTRAINT chk_club_occupancy CHECK (max_occupancy BETWEEN 20 AND 1000)
);

-- Planos de adesão.
CREATE TABLE membership_plan (
  plan_id               INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name                  VARCHAR(30)  NOT NULL UNIQUE,
  monthly_fee           NUMERIC(6,2) NOT NULL,
  max_classes_per_week  INTEGER      NOT NULL,
  all_clubs             BOOLEAN      NOT NULL DEFAULT FALSE,
  CONSTRAINT chk_plan_fee     CHECK (monthly_fee > 0),
  CONSTRAINT chk_plan_classes CHECK (max_classes_per_week BETWEEN 0 AND 14)
);

-- Funcionários, com hierarquia (supervisor_id aponta para a própria tabela).
CREATE TABLE staff (
  staff_id       INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  full_name      VARCHAR(100) NOT NULL,
  role           VARCHAR(20)  NOT NULL,
  club_id        INTEGER REFERENCES club(club_id) ON DELETE SET NULL,
  supervisor_id  INTEGER REFERENCES staff(staff_id) ON DELETE SET NULL,
  hired_on       DATE NOT NULL,
  CONSTRAINT chk_staff_role CHECK (role IN ('director','manager','trainer','reception')),
  CONSTRAINT chk_staff_not_own_supervisor CHECK (supervisor_id <> staff_id),
  -- Só o diretor-geral não pertence a um clube.
  CONSTRAINT chk_staff_club CHECK ((role = 'director') = (club_id IS NULL))
);

-- Sócios. balance = saldo pré-pago (aulas extra, penalizações).
CREATE TABLE member (
  member_id     INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  full_name     VARCHAR(100) NOT NULL,
  email         VARCHAR(120) NOT NULL UNIQUE,
  birth_date    DATE         NOT NULL,
  home_club_id  INTEGER      NOT NULL REFERENCES club(club_id) ON DELETE RESTRICT,
  plan_id       INTEGER      NOT NULL REFERENCES membership_plan(plan_id) ON DELETE RESTRICT,
  joined_on     DATE         NOT NULL DEFAULT CURRENT_DATE,
  status        VARCHAR(10)  NOT NULL DEFAULT 'active',
  balance       NUMERIC(8,2) NOT NULL DEFAULT 0,
  CONSTRAINT chk_member_status  CHECK (status IN ('active','suspended','cancelled')),
  CONSTRAINT chk_member_balance CHECK (balance >= 0),
  CONSTRAINT chk_member_email   CHECK (email LIKE '%_@_%._%'),
  -- Idade mínima de 16 anos na data de adesão. É um CHECK e não um trigger
  -- porque só depende de colunas da própria linha (ver relatório, C3).
  CONSTRAINT chk_member_min_age CHECK (birth_date <= joined_on - INTERVAL '16 years')
);

-- Salas de cada clube.
CREATE TABLE room (
  room_id   INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  club_id   INTEGER     NOT NULL REFERENCES club(club_id) ON DELETE CASCADE,
  name      VARCHAR(40) NOT NULL,
  capacity  INTEGER     NOT NULL CHECK (capacity > 0),
  UNIQUE (club_id, name)
);

-- Tipos de aula (Spinning, Yoga, ...).
CREATE TABLE class_type (
  class_type_id  INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name           VARCHAR(40) NOT NULL UNIQUE,
  duration_min   INTEGER     NOT NULL,
  intensity      SMALLINT    NOT NULL,
  CONSTRAINT chk_class_duration  CHECK (duration_min BETWEEN 15 AND 120),
  CONSTRAINT chk_class_intensity CHECK (intensity BETWEEN 1 AND 5)
);

-- Sessões concretas de uma aula, numa sala, a uma hora.
CREATE TABLE class_session (
  session_id     INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  class_type_id  INTEGER     NOT NULL REFERENCES class_type(class_type_id) ON DELETE RESTRICT,
  room_id        INTEGER     NOT NULL REFERENCES room(room_id) ON DELETE RESTRICT,
  trainer_id     INTEGER     NOT NULL REFERENCES staff(staff_id) ON DELETE RESTRICT,
  starts_at      TIMESTAMPTZ NOT NULL,
  capacity       INTEGER     NOT NULL CHECK (capacity > 0),
  booked_count   INTEGER     NOT NULL DEFAULT 0,   -- dado derivado (trigger em 06)
  -- Nunca pode haver mais reservas do que lugares.
  CONSTRAINT chk_session_not_overbooked CHECK (booked_count BETWEEN 0 AND capacity),
  UNIQUE (room_id, starts_at)
);

-- Reservas de aulas.
CREATE TABLE booking (
  booking_id  INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  session_id  INTEGER     NOT NULL REFERENCES class_session(session_id) ON DELETE CASCADE,
  member_id   INTEGER     NOT NULL REFERENCES member(member_id) ON DELETE CASCADE,
  booked_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  status      VARCHAR(10) NOT NULL DEFAULT 'booked',
  CONSTRAINT chk_booking_status CHECK (status IN ('booked','cancelled','attended','no_show')),
  UNIQUE (session_id, member_id)          -- um sócio não reserva a mesma aula duas vezes
);

-- Movimentos financeiros.
--   monthly_fee : mensalidade (cobrada por débito, tem mês de referência)
--   top_up      : carregamento de saldo
--   penalty     : penalização por faltas (descontada do saldo)
--   plan_change : diferença paga ao subir de plano
--   refund      : devolução do saldo ao cancelar
CREATE TABLE payment (
  payment_id       INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  member_id        INTEGER      NOT NULL REFERENCES member(member_id) ON DELETE RESTRICT,
  amount           NUMERIC(8,2) NOT NULL,
  kind             VARCHAR(12)  NOT NULL,
  reference_month  DATE,
  paid_at          TIMESTAMPTZ  NOT NULL DEFAULT now(),
  CONSTRAINT chk_payment_amount CHECK (amount > 0),
  CONSTRAINT chk_payment_kind   CHECK (kind IN ('monthly_fee','top_up','penalty','plan_change','refund')),
  -- Só as mensalidades têm mês de referência, e esse mês começa no dia 1.
  CONSTRAINT chk_payment_month  CHECK ((kind = 'monthly_fee') = (reference_month IS NOT NULL)
                                       AND (reference_month IS NULL OR EXTRACT(DAY FROM reference_month) = 1)),
  -- Uma só mensalidade por sócio e mês (NULLs não colidem, por isso as outras não são afetadas).
  CONSTRAINT uq_payment_month UNIQUE (member_id, kind, reference_month)
);

-- Entradas e saídas nos clubes (tabela grande, > 10 000 linhas).
CREATE TABLE checkin (
  checkin_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  member_id       INTEGER     NOT NULL REFERENCES member(member_id) ON DELETE CASCADE,
  club_id         INTEGER     NOT NULL REFERENCES club(club_id) ON DELETE CASCADE,
  checked_in_at   TIMESTAMPTZ NOT NULL,
  checked_out_at  TIMESTAMPTZ,
  CONSTRAINT chk_checkin_order CHECK (checked_out_at IS NULL OR checked_out_at > checked_in_at)
);

-- Auditoria (preenchida pelo trigger de auditoria em 06).
CREATE TABLE audit_log (
  audit_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  TEXT        NOT NULL,
  operation   TEXT        NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE')),
  row_pk      TEXT,
  old_row     JSONB,
  new_row     JSONB,
  changed_by  TEXT        NOT NULL DEFAULT current_user,
  changed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
