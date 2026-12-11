-- LeetCode 602 | MySQL 8
WITH friendships AS (
    SELECT requester_id AS id FROM RequestAccepted
    UNION ALL
    SELECT accepter_id AS id FROM RequestAccepted
)
SELECT id, COUNT(*) AS num
FROM friendships
GROUP BY id
ORDER BY num DESC
LIMIT 1;
