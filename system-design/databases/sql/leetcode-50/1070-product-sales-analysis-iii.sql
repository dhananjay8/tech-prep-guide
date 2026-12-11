-- LeetCode 1070 | MySQL 8
WITH first_year AS (
    SELECT product_id, MIN(year) AS first_year
    FROM Sales
    GROUP BY product_id
)
SELECT s.product_id, f.first_year, s.quantity, s.price
FROM Sales AS s
JOIN first_year AS f ON f.product_id = s.product_id AND f.first_year = s.year;
