-- LeetCode 196 | MySQL 8
DELETE newer
FROM Person AS newer
JOIN Person AS older ON newer.email = older.email AND newer.id > older.id;
