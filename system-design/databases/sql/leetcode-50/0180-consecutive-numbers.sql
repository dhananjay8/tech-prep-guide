-- LeetCode 180 | MySQL 8
WITH neighbors AS (
    SELECT num, LAG(num, 1) OVER (ORDER BY id) AS prev_num,
           LAG(num, 2) OVER (ORDER BY id) AS prev_prev_num
    FROM Logs
)
SELECT DISTINCT num AS ConsecutiveNums
FROM neighbors
WHERE num = prev_num AND num = prev_prev_num;
