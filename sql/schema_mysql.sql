-- sqlfluff:dialect:mysql
-- MariaDB / MySQL schema for Menu Based Rules v3.0.0+
-- Run once as a privileged DBA user, then grant EXECUTE on
-- sp_rules_get_agreement and sp_rules_upsert_agreement to the game server
-- database account.

CREATE TABLE IF NOT EXISTS sm_rules_agreements (
    steamid64 VARCHAR(32) NOT NULL,
    agreed_at BIGINT NOT NULL,
    PRIMARY KEY (steamid64)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

DELIMITER //

DROP PROCEDURE IF EXISTS sp_rules_get_agreement//
CREATE PROCEDURE sp_rules_get_agreement (
    IN p_steamid64 VARCHAR(32)
)
BEGIN
    SELECT agreed_at
    FROM sm_rules_agreements
    WHERE steamid64 = p_steamid64
    ORDER BY steamid64 ASC
    LIMIT 1;
END//

DROP PROCEDURE IF EXISTS sp_rules_upsert_agreement//
CREATE PROCEDURE sp_rules_upsert_agreement (
    IN p_steamid64 VARCHAR(32),
    IN p_agreed_at BIGINT
)
BEGIN
    INSERT INTO sm_rules_agreements (steamid64, agreed_at)
    VALUES (p_steamid64, p_agreed_at)
    ON DUPLICATE KEY UPDATE
        agreed_at = VALUES (agreed_at);
END//

DELIMITER ;
