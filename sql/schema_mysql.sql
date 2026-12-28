-- sqlfluff:dialect:mysql
-- MariaDB / MySQL schema for Menu Based Rules v3.0.0+
-- Run once as a privileged DBA user, then grant only SELECT, INSERT, UPDATE
-- on sm_rules_agreements to the game server's database account.

CREATE TABLE IF NOT EXISTS sm_rules_agreements (
    steamid64 VARCHAR(32) NOT NULL,
    agreed_at BIGINT NOT NULL,
    PRIMARY KEY (steamid64)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;
