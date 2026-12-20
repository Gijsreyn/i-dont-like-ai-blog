SELECT c.table_schema, c.table_name, c.column_name
FROM information_schema.columns AS c
LEFT JOIN information_schema.column_tags AS t
  ON  t.schema_name = c.table_schema
  AND t.table_name  = c.table_name
  AND t.column_name = c.column_name
  AND t.tag_name IN ('pii', 'sensitivity')
WHERE c.table_schema NOT IN ('information_schema', 'governance')
  AND c.column_name RLIKE '(?i)(email|phone|iban|salary|birth)'
  AND t.tag_name IS NULL;
