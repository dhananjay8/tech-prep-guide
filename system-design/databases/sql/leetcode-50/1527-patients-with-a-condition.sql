-- LeetCode 1527 | MySQL 8
SELECT patient_id, patient_name, conditions
FROM Patients
WHERE REGEXP_LIKE(conditions, '(^| )DIAB1', 'c');
