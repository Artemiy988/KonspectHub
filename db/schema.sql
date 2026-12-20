-- ============================================================================
-- Проект: «КонспектХаб» — платформа обмена конспектами с системой репутации
-- Файл: schema.sql
-- Описание: Целевая схема базы данных PostgreSQL (версия 14+).
-- Статус: проект схемы; в демо-прототипе (konspekthub.html) БД не подключена,
--         а та же логика (формула репутации, лимиты, жалобы) реализована в браузере.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'note_status') THEN
        CREATE TYPE note_status AS ENUM (
            'PUBLISHED',   -- Опубликован
            'HIDDEN',      -- Скрыт после 3 жалоб, ждёт решения модератора
            'DELETED'      -- Удалён модератором (подтверждённый плагиат)
        );
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'report_status') THEN
        CREATE TYPE report_status AS ENUM ('OPEN', 'CONFIRMED', 'DISMISSED');
    END IF;
END$$;

-- 1. Пользователи
CREATE TABLE IF NOT EXISTS users (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email            VARCHAR(120) NOT NULL UNIQUE,
    display_name     VARCHAR(100) NOT NULL,
    role             VARCHAR(20)  NOT NULL DEFAULT 'STUDENT'
                     CHECK (role IN ('STUDENT', 'MODERATOR', 'ADMIN')),
    bonus_points     INT          NOT NULL DEFAULT 0,      -- бонус за оценки чужих конспектов
    plagiarism_count INT          NOT NULL DEFAULT 0,      -- P: подтверждённые плагиаты
    false_reports    INT          NOT NULL DEFAULT 0,      -- F: отклонённые (ложные) жалобы
    banned_until     TIMESTAMPTZ,                          -- блокировка загрузки на 7 дней
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- 2. Справочник уровней репутации и лимитов загрузки
CREATE TABLE IF NOT EXISTS levels (
    name          VARCHAR(20) PRIMARY KEY,
    min_points    INT NOT NULL,
    uploads_day   INT NOT NULL CHECK (uploads_day > 0),
    uploads_week  INT NOT NULL CHECK (uploads_week > 0),
    rating_weight NUMERIC(3,1) NOT NULL DEFAULT 1.0
);

-- 3. Конспекты (метаданные; сам файл лежит в файловом хранилище по file_key)
CREATE TABLE IF NOT EXISTS notes (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    author_id   UUID         NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    title       VARCHAR(200) NOT NULL,
    subject     VARCHAR(120) NOT NULL,
    teacher     VARCHAR(120) NOT NULL,
    semester    VARCHAR(30)  NOT NULL,
    tags        TEXT[]       NOT NULL DEFAULT '{}',
    file_key    VARCHAR(255) NOT NULL,
    file_type   VARCHAR(50)  NOT NULL CHECK (file_type IN ('application/pdf','image/jpeg','image/png')),
    file_size   INT          NOT NULL CHECK (file_size > 0 AND file_size <= 20971520),
    file_hash   CHAR(64)     NOT NULL,                     -- SHA-256 для поиска дубликатов
    status      note_status  NOT NULL DEFAULT 'PUBLISHED',
    needs_review BOOLEAN     NOT NULL DEFAULT FALSE,       -- похожее название у другого автора
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- Защита от точных дубликатов: один и тот же файл нельзя загрузить дважды
CREATE UNIQUE INDEX IF NOT EXISTS uq_notes_hash_alive
    ON notes (file_hash) WHERE status <> 'DELETED';
CREATE INDEX IF NOT EXISTS idx_notes_catalog ON notes (subject, teacher, semester) WHERE status = 'PUBLISHED';
CREATE INDEX IF NOT EXISTS idx_notes_author ON notes (author_id, created_at DESC);

-- 4. Оценки и комментарии (одна оценка пользователя на конспект)
CREATE TABLE IF NOT EXISTS ratings (
    id         BIGSERIAL PRIMARY KEY,
    note_id    UUID     NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    user_id    UUID     NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    value      SMALLINT NOT NULL CHECK (value BETWEEN 1 AND 5),
    comment    VARCHAR(1000) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (note_id, user_id)
);

-- 5. Скачивания (уникальные по паре «пользователь — конспект»)
CREATE TABLE IF NOT EXISTS downloads (
    note_id    UUID NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    user_id    UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (note_id, user_id)
);

-- 6. Жалобы на плагиат
CREATE TABLE IF NOT EXISTS reports (
    id           BIGSERIAL PRIMARY KEY,
    note_id      UUID          NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    reporter_id  UUID          NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    reason       VARCHAR(500)  NOT NULL,
    status       report_status NOT NULL DEFAULT 'OPEN',
    moderator_id UUID          REFERENCES users(id),
    decided_at   TIMESTAMPTZ,
    created_at   TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    UNIQUE (note_id, reporter_id)
);

-- 7. Журнал изменений репутации (история начислений в личном кабинете)
CREATE TABLE IF NOT EXISTS reputation_log (
    id         BIGSERIAL PRIMARY KEY,
    user_id    UUID        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    delta      INT         NOT NULL,
    reason     VARCHAR(200) NOT NULL,
    ref_note   UUID        REFERENCES notes(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_replog_user ON reputation_log (user_id, created_at DESC);

-- Репутация считается по формуле R = 2·A + floor(D/5) − N − 30·P − 5·F + bonus (не меньше 0)
CREATE OR REPLACE VIEW user_reputation AS
SELECT u.id AS user_id,
       GREATEST(0,
         2 * COALESCE(s.a, 0) + COALESCE(s.d, 0) / 5 - COALESCE(s.n, 0)
         - 30 * u.plagiarism_count - 5 * u.false_reports + u.bonus_points) AS points
FROM users u
LEFT JOIN (
    SELECT n.author_id,
           COUNT(*) FILTER (WHERE r.value >= 4) AS a,
           COUNT(*) FILTER (WHERE r.value <= 2) AS n,
           (SELECT COUNT(*) FROM downloads d JOIN notes n2 ON n2.id = d.note_id
             WHERE n2.author_id = n.author_id AND n2.status <> 'DELETED') AS d
    FROM notes n LEFT JOIN ratings r ON r.note_id = n.id
    WHERE n.status <> 'DELETED'
    GROUP BY n.author_id
) s ON s.author_id = u.id;

INSERT INTO levels (name, min_points, uploads_day, uploads_week, rating_weight) VALUES
    ('Новичок', 0, 1, 3, 1.0),
    ('Участник', 20, 3, 21, 1.0),
    ('Эксперт', 100, 10, 70, 1.5)
ON CONFLICT (name) DO NOTHING;
