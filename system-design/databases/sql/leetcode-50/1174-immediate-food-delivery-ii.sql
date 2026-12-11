-- LeetCode 1174 | MySQL 8
WITH first_orders AS (
    SELECT customer_id, MIN(order_date) AS first_date
    FROM Delivery
    GROUP BY customer_id
)
SELECT ROUND(100.0 * AVG(CASE WHEN d.order_date = d.customer_pref_delivery_date
                              THEN 1 ELSE 0 END), 2) AS immediate_percentage
FROM Delivery AS d
JOIN first_orders AS f
  ON f.customer_id = d.customer_id AND f.first_date = d.order_date;
