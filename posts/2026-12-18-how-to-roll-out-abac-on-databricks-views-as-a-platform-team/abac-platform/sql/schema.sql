CREATE SCHEMA IF NOT EXISTS sales;

ALTER SCHEMA sales SET TAGS ('classification' = 'unverified');

GRANT USE SCHEMA ON SCHEMA sales TO `analysts`;
