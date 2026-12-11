-- LeetCode 1068 | MySQL 8
SELECT p.product_name, s.year, s.price
FROM Sales AS s
JOIN Product AS p ON p.product_id = s.product_id;
