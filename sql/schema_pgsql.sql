-- PostgreSQL schema for Menu Based Rules v3.0.0+
-- Run once as a privileged DBA user, then grant EXECUTE on
-- fn_rules_get_agreement and fn_rules_upsert_agreement to the game server
-- database account.

CREATE TABLE IF NOT EXISTS sm_rules_agreements (
    steamid64 VARCHAR(32) PRIMARY KEY NOT NULL,
    agreed_at BIGINT NOT NULL
);

CREATE OR REPLACE FUNCTION fn_rules_get_agreement(
    p_steamid64 VARCHAR(32)
)
RETURNS TABLE (agreed_at BIGINT)
LANGUAGE sql
STABLE
AS $$
    SELECT a.agreed_at
    FROM sm_rules_agreements AS a
    WHERE a.steamid64 = p_steamid64
    ORDER BY a.steamid64 ASC
    LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION fn_rules_upsert_agreement(
    p_steamid64 VARCHAR(32),
    p_agreed_at BIGINT
)
RETURNS VOID
LANGUAGE sql
AS $$
    INSERT INTO sm_rules_agreements (steamid64, agreed_at)
    VALUES (p_steamid64, p_agreed_at)
    ON CONFLICT (steamid64) DO UPDATE SET
        agreed_at = EXCLUDED.agreed_at;
$$;
