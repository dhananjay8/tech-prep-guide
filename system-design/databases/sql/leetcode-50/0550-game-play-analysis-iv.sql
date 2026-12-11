-- LeetCode 550 | MySQL 8
WITH first_logins AS (
    SELECT player_id, MIN(event_date) AS first_date
    FROM Activity
    GROUP BY player_id
)
SELECT ROUND(COUNT(DISTINCT a.player_id) / COUNT(*), 2) AS fraction
FROM first_logins AS f
LEFT JOIN Activity AS a
  ON a.player_id = f.player_id
 AND a.event_date = DATE_ADD(f.first_date, INTERVAL 1 DAY);
