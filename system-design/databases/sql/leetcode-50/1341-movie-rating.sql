-- LeetCode 1341 | MySQL 8
SELECT results
FROM (
    (SELECT 1 AS result_order, u.name AS results
     FROM MovieRating AS r
     JOIN Users AS u ON u.user_id = r.user_id
     GROUP BY u.user_id, u.name
     ORDER BY COUNT(*) DESC, u.name
     LIMIT 1)
    UNION ALL
    (SELECT 2 AS result_order, m.title AS results
     FROM MovieRating AS r
     JOIN Movies AS m ON m.movie_id = r.movie_id
     WHERE r.created_at >= '2020-02-01' AND r.created_at < '2020-03-01'
     GROUP BY m.movie_id, m.title
     ORDER BY AVG(r.rating) DESC, m.title
     LIMIT 1)
) AS winners
ORDER BY result_order;
