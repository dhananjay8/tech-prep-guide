-- LeetCode 626 | MySQL 8
SELECT CASE WHEN MOD(id, 2) = 0 THEN id - 1
            WHEN id = (SELECT MAX(id) FROM Seat) THEN id
            ELSE id + 1 END AS id,
       student
FROM Seat
ORDER BY id;
