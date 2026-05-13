DROP TABLE IF EXISTS orders;
CREATE TABLE orders (
    id      SERIAL PRIMARY KEY,
    user_id INT NOT NULL,
    amount  NUMERIC(10, 2) NOT NULL,
    status  TEXT NOT NULL DEFAULT 'new'
);
INSERT INTO orders (user_id, amount, status) VALUES
    (1, 100.00, 'paid'),
    (1, 200.00, 'paid'),
    (2,  50.00, 'paid');



BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT COUNT(*) AS cnt, SUM(amount) AS total
FROM orders
WHERE user_id = 1 AND status = 'paid';
SELECT COUNT(*) AS cnt, SUM(amount) AS total
FROM orders
WHERE user_id = 1 AND status = 'paid';
COMMIT;



BEGIN;
INSERT INTO orders (user_id, amount, status)
VALUES (1, 500.00, 'paid');
COMMIT;


