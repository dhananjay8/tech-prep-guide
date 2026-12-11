-- LeetCode 595 | MySQL 8
SELECT name, population, area
FROM World
WHERE area >= 3000000 OR population >= 25000000;
