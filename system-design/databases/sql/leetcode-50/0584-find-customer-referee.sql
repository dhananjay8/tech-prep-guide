-- LeetCode 584 | MySQL 8
SELECT name
FROM Customer
WHERE referee_id <> 2 OR referee_id IS NULL;
