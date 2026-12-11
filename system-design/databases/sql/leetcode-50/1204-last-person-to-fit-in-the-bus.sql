-- LeetCode 1204 | MySQL 8
WITH boarding AS (
    SELECT person_name, turn,
           SUM(weight) OVER (ORDER BY turn ROWS UNBOUNDED PRECEDING) AS total_weight
    FROM Queue
)
SELECT person_name
FROM boarding
WHERE total_weight <= 1000
ORDER BY turn DESC
LIMIT 1;
