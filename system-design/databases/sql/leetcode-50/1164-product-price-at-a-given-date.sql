-- LeetCode 1164 | MySQL 8
WITH ranked_prices AS (
    SELECT product_id, new_price,
           ROW_NUMBER() OVER (PARTITION BY product_id ORDER BY change_date DESC) AS rn
    FROM Products
    WHERE change_date <= '2019-08-16'
)
SELECT products.product_id, COALESCE(prices.new_price, 10) AS price
FROM (SELECT DISTINCT product_id FROM Products) AS products
LEFT JOIN ranked_prices AS prices
  ON prices.product_id = products.product_id AND prices.rn = 1;
