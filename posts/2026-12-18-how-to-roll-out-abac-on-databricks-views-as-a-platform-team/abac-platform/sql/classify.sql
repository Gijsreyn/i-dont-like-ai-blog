ALTER TABLE sales.customers ALTER COLUMN email SET TAGS ('pii' = 'email');

ALTER VIEW sales.customer_value ALTER COLUMN email SET TAGS ('pii' = 'email');

ALTER VIEW sales.customer_value ALTER COLUMN lifetime_value SET TAGS ('sensitivity' = 'confidential');

ALTER TABLE sales.customers SET TAGS ('classification' = 'verified');

ALTER TABLE sales.orders SET TAGS ('classification' = 'verified');

ALTER VIEW sales.customer_value SET TAGS ('classification' = 'verified');
