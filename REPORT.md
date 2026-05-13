# Отчёт: аномалии изоляции в SQL

## Какие аномалии были выбраны

Воспроизведены все четыре аномалии из списка задания:

1. **Dirty read** — на MySQL 8 / InnoDB, уровень `READ UNCOMMITTED`.
2. **Non-repeatable read** — на PostgreSQL 14, уровень `READ COMMITTED`.
3. **Phantom read** — на PostgreSQL 14, уровень `READ COMMITTED`.
4. **Lost update** — на PostgreSQL 14, уровень `READ COMMITTED`.

Для dirty read используется MySQL, потому что PostgreSQL по архитектуре не позволяет воспроизвести эту аномалию: даже при явном `SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED` он работает как `READ COMMITTED`. На MySQL/InnoDB `READ UNCOMMITTED` действительно отдаёт незакоммиченные значения.

SQL-скрипты сценариев лежат в [scripts/](scripts/):
- [01_dirty_read.sql](scripts/01_dirty_read.sql)
- [02_non_repeatable_read.sql](scripts/02_non_repeatable_read.sql)
- [03_phantom_read.sql](scripts/03_phantom_read.sql)
- [04_lost_update.sql](scripts/04_lost_update.sql)

Каждый файл содержит блок подготовки таблицы (`DROP / CREATE / INSERT`) и две транзакции (Сессия A и Сессия B), которые проигрываются вручную в двух параллельных сессиях клиента БД.

---

## 1. Dirty Read

### Шаги воспроизведения

1. В одной из MySQL-сессий создаётся таблица `accounts` с двумя строками (Alice = 1000, Bob = 500).
2. **Сессия A**: `SET SESSION TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;` → `START TRANSACTION;` → `UPDATE accounts SET balance = balance - 700 WHERE id = 1;` — баланс Alice внутри незакоммиченной T1 = 300.
3. **Сессия B** (параллельно, до того как A закоммитит): `SET SESSION TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;` → `START TRANSACTION;` → `SELECT balance FROM accounts WHERE id = 1;` — видит **300.00** (грязное чтение).
4. **Сессия A**: `ROLLBACK;` — в БД баланс остался 1000.
5. **Сессия B**: повторный `SELECT` после ROLLBACK A показывает **1000.00**, то есть значение 300, увиденное раньше, в БД никогда не существовало.

### Полученный результат

Сессия A (MySQL) — UPDATE и ROLLBACK:

![dirty read — session A](scrin/Снимок%20экрана%202026-05-13%20135312.png)

Сессия B (MySQL) — видит грязное 300, после COMMIT и ROLLBACK у A снова видит 1000:

![dirty read — session B](scrin/Снимок%20экрана%202026-05-13%20135320.png)

Сессия B приняла решение на основе значения `300`, которое в БД никогда не было зафиксировано.

### Как её можно избежать

- Использовать уровень изоляции **не ниже `READ COMMITTED`** — это значение по умолчанию в PostgreSQL, Oracle, MS SQL Server.
- В PostgreSQL dirty read невозможен в принципе: даже `READ UNCOMMITTED` интерпретируется как `READ COMMITTED`. То есть простой выбор PostgreSQL в качестве СУБД полностью закрывает класс этих багов.
- На уровне приложения — не принимать никаких бизнес-решений по данным, источник которых ещё не сделал `COMMIT`.

---

## 2. Non-Repeatable Read

### Шаги воспроизведения

1. Создаётся таблица `accounts` (Alice = 1000, Bob = 500).
2. **Сессия A**: `BEGIN;` → `SET TRANSACTION ISOLATION LEVEL READ COMMITTED;` → `SELECT balance FROM accounts WHERE id = 1;` — возвращает **1000.00**.
3. **Сессия B** (параллельно): `BEGIN;` → `UPDATE accounts SET balance = balance - 200 WHERE id = 1;` → `COMMIT;` — баланс зафиксирован = 800.
4. **Сессия A**: повторный `SELECT balance FROM accounts WHERE id = 1;` — возвращает **800.00** внутри той же транзакции.
5. **Сессия A**: `COMMIT;`.

### Полученный результат

Сессия A — два одинаковых SELECT в одной транзакции вернули разные значения:

![non-repeatable read — session A](scrin/Снимок%20экрана%202026-05-13%20134808.png)

Сессия B — параллельный UPDATE с COMMIT между двумя чтениями A:

![non-repeatable read — session B](scrin/Снимок%20экрана%202026-05-13%20134819.png)

В пределах одной транзакции `T1` значение баланса Alice изменилось с `1000.00` на `800.00`, хотя сама `T1` его не трогала. Это и есть non-repeatable read.

### Как её можно избежать

- Поднять уровень изоляции до **`REPEATABLE READ`**: `BEGIN; SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`. В PostgreSQL это даёт MVCC-снимок данных на момент начала транзакции — повторный SELECT гарантированно вернёт `1000.00`.
- Явно заблокировать строку: `SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;` — тогда сессия B будет ждать освобождения блокировки до `COMMIT` сессии A.
- Архитектурно: прочитать значение один раз и работать с локальной копией, не делая повторных чтений внутри транзакции.

---

## 3. Phantom Read

### Шаги воспроизведения

1. Создаётся таблица `orders` с тремя строками: для `user_id = 1` две строки на сумму 300, для `user_id = 2` одна строка.
2. **Сессия A**: `BEGIN;` → `SET TRANSACTION ISOLATION LEVEL READ COMMITTED;` → `SELECT COUNT(*), SUM(amount) FROM orders WHERE user_id = 1 AND status = 'paid';` — возвращает **(2, 300.00)**.
3. **Сессия B** (параллельно): `BEGIN;` → `INSERT INTO orders (user_id, amount, status) VALUES (1, 500.00, 'paid');` → `COMMIT;`.
4. **Сессия A**: тот же агрегирующий запрос — возвращает **(3, 800.00)**.
5. **Сессия A**: `COMMIT;`.

### Полученный результат

Сессия A — два одинаковых агрегата вернули разное количество строк:

![phantom read — session A](scrin/Снимок%20экрана%202026-05-13%20135000.png)

Сессия B — параллельный INSERT новой строки с `user_id = 1, status = 'paid'`:

![phantom read — session B](scrin/Снимок%20экрана%202026-05-13%20135007.png)

В пределах одной транзакции `T1` появилась "фантомная" строка, которую `T1` не вставляла. Отличие от non-repeatable read — меняется набор строк, а не значение в уже прочитанной строке.

### Как её можно избежать

- **`SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`**. В PostgreSQL благодаря MVCC уже этот уровень исключает фантомы (в отличие от стандарта SQL, где для этого требуется `SERIALIZABLE`).
- **`SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;`** — гарантия отсутствия фантомов во всех СУБД. PostgreSQL реализует его через SSI (Serializable Snapshot Isolation): при конфликте одна транзакция падает с ошибкой `40001 could not serialize access`, приложение должно сделать retry.
- `SELECT ... FOR UPDATE` **не помогает** против phantom read — блокируются только уже существующие строки, а `INSERT` новой не блокируется. Радикальное решение через блокировку всей таблицы (`LOCK TABLE orders IN SHARE MODE`) убивает параллелизм и в продакшене не применяется.

---

## 4. Lost Update

### Шаги воспроизведения

1. Создаётся таблица `accounts` (Alice = 1000, Bob = 500).
2. **Сессия A** (списывает 200): `BEGIN;` → `SET TRANSACTION ISOLATION LEVEL READ COMMITTED;` → `SELECT balance FROM accounts WHERE id = 1;` — видит 1000, приложение считает: новый баланс = 1000 − 200 = 800.
3. **Сессия B** (параллельно, списывает 300): `BEGIN;` → `SELECT balance FROM accounts WHERE id = 1;` — тоже видит 1000, приложение считает: 1000 − 300 = 700. → `UPDATE accounts SET balance = 700 WHERE id = 1;` → `COMMIT;`.
4. **Сессия A**: `UPDATE accounts SET balance = 800 WHERE id = 1;` → `COMMIT;`. Баланс перезаписан на 800.
5. Финальный `SELECT balance FROM accounts WHERE id = 1;` показывает **800.00**.

Ожидаемое корректное значение: `1000 − 200 − 300 = 500.00`. Списание сессии B (на 300) полностью потеряно.

### Полученный результат

Сессия A — читает 1000, в конце записывает 800 и видит финальный баланс = 800 (а должно быть 500):

![lost update — session A](scrin/Снимок%20экрана%202026-05-13%20135214.png)

Сессия B — параллельно читает те же 1000 и записывает 700 (которое тут же перетирается сессией A):

![lost update — session B](scrin/Снимок%20экрана%202026-05-13%20135225.png)

Класс ошибки — read-modify-write на клиенте без блокировок или проверки версии. Формально на уровне `READ COMMITTED` оба UPDATE отработали штатно (нет ни ошибки сериализации, ни блокировки), но логически одно из бизнес-обновлений потеряно — именно это и называется lost update.

### Как её можно избежать

1. **Атомарный UPDATE** без read-modify-write на клиенте — лучший вариант, когда новое значение выражается через старое:
   ```sql
   UPDATE accounts SET balance = balance - 200 WHERE id = 1;
   UPDATE accounts SET balance = balance - 300 WHERE id = 1;
   ```
   PostgreSQL автоматически берёт row-level lock на время `UPDATE`. Второй UPDATE дождётся первого и применит вычитание к актуальному значению. Итог гарантированно = 500.

2. **Пессимистичная блокировка** через `SELECT ... FOR UPDATE` — когда вычисление сложное и не сводится к арифметике в SQL:
   ```sql
   BEGIN;
   SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;
   -- бизнес-логика на стороне приложения
   UPDATE accounts SET balance = $calculated WHERE id = 1;
   COMMIT;
   ```
   Вторая сессия зависает на `SELECT FOR UPDATE` до конца первой транзакции.

3. **Оптимистичная блокировка** через колонку `version`:
   ```sql
   ALTER TABLE accounts ADD COLUMN version INT NOT NULL DEFAULT 0;
   -- читаем (balance, version)
   UPDATE accounts SET balance = $new, version = version + 1
   WHERE id = 1 AND version = $read_version;
   -- если затронуто 0 строк — кто-то опередил, retry
   ```

4. **Уровень `REPEATABLE READ` или `SERIALIZABLE`**: PostgreSQL обнаружит конфликт записи и откатит одну из транзакций с ошибкой `could not serialize access due to concurrent update`. Приложение ловит её и делает retry с самого начала транзакции.

---

## Сводная таблица: на каком уровне аномалия исчезает

| Аномалия            | Воспроизводится на        | Исключается на                     | Из приложения                                 |
|---------------------|---------------------------|------------------------------------|------------------------------------------------|
| Dirty read          | `READ UNCOMMITTED` (MySQL) | `READ COMMITTED`                   | Не читать незакоммиченное                      |
| Non-repeatable read | `READ COMMITTED`          | `REPEATABLE READ`                  | `SELECT ... FOR UPDATE`                        |
| Phantom read        | `READ COMMITTED`          | `REPEATABLE READ` (PG) / `SERIALIZABLE` (стандарт) | Предикатные блокировки / SERIALIZABLE          |
| Lost update         | `READ COMMITTED`          | `REPEATABLE READ` (с retry на `40001`) | Атомарный `UPDATE`, `FOR UPDATE`, колонка `version` |

## Конфигурация эксперимента

- **PostgreSQL 14** для сценариев 2, 3, 4 — запущен в Docker (`postgres:14`).
- **MySQL 8 / InnoDB** для сценария 1 (dirty read) — запущен в Docker (`mysql:8`).
- Каждый сценарий проигрывался вручную в **двух параллельных сессиях** `psql` / `mysql`, чтобы добиться нужного чередования команд между T1 и T2.
- Скриншоты в каталоге [scrin/](scrin/) — по два на сценарий (Сессия A + Сессия B).
