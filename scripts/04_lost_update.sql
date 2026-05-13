DROP TABLE IF EXISTS accounts;
CREATE TABLE accounts (
    id      INT PRIMARY KEY,
    owner   TEXT NOT NULL,
    balance NUMERIC(12, 2) NOT NULL CHECK (balance >= 0)
);
INSERT INTO accounts (id, owner, balance) VALUES
    (1, 'Alice', 1000.00),
    (2, 'Bob',    500.00);


BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM accounts WHERE id = 1;
UPDATE accounts SET balance = 800 WHERE id = 1;
COMMIT;



BEGIN;
SELECT balance FROM accounts WHERE id = 1;
UPDATE accounts SET balance = 700 WHERE id = 1;
COMMIT;
