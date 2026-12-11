-- LeetCode 1321 | MySQL 8
WITH daily AS (
    SELECT visited_on, SUM(amount) AS amount
    FROM Customer
    GROUP BY visited_on
)
SELECT current_day.visited_on, SUM(window_day.amount) AS amount,
       ROUND(SUM(window_day.amount) / 7, 2) AS average_amount
FROM daily AS current_day
JOIN daily AS window_day
  ON window_day.visited_on BETWEEN DATE_SUB(current_day.visited_on, INTERVAL 6 DAY)
                               AND current_day.visited_on
WHERE current_day.visited_on >= DATE_ADD((SELECT MIN(visited_on) FROM daily), INTERVAL 6 DAY)
GROUP BY current_day.visited_on
ORDER BY current_day.visited_on;
