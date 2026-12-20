CREATE TABLE IF NOT EXISTS sales.customers AS
SELECT * FROM VALUES
  (1, 'Anna', 'anna@idontlikeai.dev'),
  (2, 'Bram', 'bram@idontlikeai.dev'),
  (3, 'Carla', 'carla@idontlikeai.dev')
AS t(customer_id, name, email);

CREATE TABLE IF NOT EXISTS sales.orders AS
SELECT order_id, customer_id, CAST(amount AS DECIMAL(10, 2)) AS amount FROM VALUES
  (101, 1, 120.00),
  (102, 1, 80.50),
  (103, 2, 15.00),
  (104, 3, 990.00)
AS t(order_id, customer_id, amount);

CREATE OR REPLACE VIEW sales.customer_value AS
SELECT c.customer_id, c.name, c.email, SUM(o.amount) AS lifetime_value
FROM sales.customers AS c
JOIN sales.orders AS o ON o.customer_id = c.customer_id
GROUP BY c.customer_id, c.name, c.email;

GRANT SELECT ON VIEW sales.customer_value TO `analysts`;
