CREATE SCHEMA IF NOT EXISTS governance COMMENT 'Functions for the ABAC policies. Owned by the platform team.';

CREATE OR REPLACE FUNCTION governance.hide_every_row()
RETURNS BOOLEAN
RETURN FALSE;

CREATE OR REPLACE FUNCTION governance.mask_email(email STRING)
RETURNS STRING
DETERMINISTIC
RETURN IF(email LIKE '%@%', CONCAT(LEFT(email, 1), '***@', SUBSTRING_INDEX(email, '@', -1)), '***');

CREATE OR REPLACE FUNCTION governance.hide_amount(amount DOUBLE)
RETURNS DOUBLE
DETERMINISTIC
RETURN CAST(NULL AS DOUBLE);
