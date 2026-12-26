-- Ada4Microservices Demo Schema (PostgreSQL 19)
-- Validated at runtime by PG_Data.Schema.Schema_Batch_Validator.

CREATE TABLE public.app_sessions (
    token_hash          BYTEA        PRIMARY KEY,
    subject             TEXT         NOT NULL,
    created_at          TIMESTAMPTZ  NOT NULL,
    last_seen_at        TIMESTAMPTZ  NOT NULL,
    expires_at          TIMESTAMPTZ  NOT NULL,
    absolute_expires_at TIMESTAMPTZ  NOT NULL,
    revoked             BOOLEAN      NOT NULL DEFAULT FALSE,
    revoked_at          TIMESTAMPTZ,
    metadata            TEXT
);

CREATE INDEX idx_app_sessions_subject ON public.app_sessions (subject);

CREATE TABLE public.otp_challenges (
    id            UUID         PRIMARY KEY,
    subject       TEXT         NOT NULL,
    kind          SMALLINT     NOT NULL,
    code_hash     BYTEA        NOT NULL,
    created_at    TIMESTAMPTZ  NOT NULL,
    expires_at    TIMESTAMPTZ  NOT NULL,
    attempt_count INTEGER      NOT NULL DEFAULT 0,
    max_attempts  INTEGER      NOT NULL DEFAULT 5,
    consumed      BOOLEAN      NOT NULL DEFAULT FALSE,
    consumed_at   TIMESTAMPTZ
);

CREATE INDEX idx_otp_challenges_subject_created
    ON public.otp_challenges (subject, created_at DESC);

CREATE TABLE public.vault_items (
    id             BIGSERIAL    PRIMARY KEY,
    owner          TEXT         NOT NULL,
    title          TEXT         NOT NULL,
    body           TEXT         NOT NULL,
    enrichment_tag TEXT         NOT NULL,
    risk_score     INTEGER      NOT NULL,
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_vault_items_owner ON public.vault_items (owner, id DESC);
