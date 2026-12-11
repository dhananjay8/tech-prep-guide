-- LeetCode 1683 | MySQL 8
SELECT tweet_id
FROM Tweets
WHERE CHAR_LENGTH(content) > 15;
