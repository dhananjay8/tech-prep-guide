# SQL: Fundamentals and Relational Data Modeling

## 1. Mental Model and Building Blocks

SQL describes the result you want. A relational DBMS chooses an execution plan, stores rows and indexes, coordinates transactions, and recovers after failures. SQL is a language, not a storage engine or a scaling strategy.

| Building block | Meaning |
|---|---|
| Database | Organized data and its logical objects |
| DBMS | Software managing queries, storage, concurrency, recovery, security and metadata |
| Server/instance | Running database service; one instance may contain several databases |
| Schema | Namespace for tables, views and routines; MySQL commonly treats schema/database as synonyms |
| Table/relation | Records with named, typed attributes |
| Row/tuple | One record |
| Column/attribute | One field with a domain/type |
| Catalog | Definitions, constraints, dependencies, permissions and statistics |
| View | Stored query definition; normally evaluated when queried |
| Materialized view | Stored query result requiring refresh or incremental maintenance |

- Tables and results have no guaranteed order without `ORDER BY`.
- The relational model uses sets; SQL commonly uses bags, so duplicate rows remain unless removed explicitly.
- Relational algebra: selection filters rows, projection chooses attributes, joins combine relations, and union/difference combine sets. SQL translates these ideas into executable operators.
- Relational calculus describes results through predicates rather than an operator sequence. Both are logical foundations, not physical execution plans.
- DDL, transaction semantics, functions and optimizer behavior differ by engine. Examples below use common SQL supported by PostgreSQL and MySQL 8 unless labeled otherwise.

### 1.1 Database families

| Family | Model and useful access pattern | Examples |
|---|---|---|
| Relational | Tables, joins, constraints, multi-row transactions | PostgreSQL, MySQL/InnoDB, SQL Server, Oracle |
| Key-value | Key lookup; value may be opaque or structured | Redis, Memcached; DynamoDB key access |
| Document | Nested aggregate fetched or updated together | MongoDB |
| Wide-column | Partition key plus ordered rows; query-first distributed access | Cassandra, HBase |
| Graph | Vertices/edges and relationship traversal | Neo4j |
| Analytical columnar | Scan selected columns across many rows | Redshift, BigQuery, Snowflake, ClickHouse |

Wide-column is not columnar analytics. Cassandra stores partitioned rows; it is not interchangeable with a warehouse scanning contiguous column vectors.

## 2. Keys, Constraints and Data Types

| Concept | Definition | Small example |
|---|---|---|
| Superkey | Any column set uniquely identifying a row | `{id}` or `{id,email}` |
| Candidate key | Minimal superkey | `id`; also non-null unique `email` |
| Primary key | Chosen candidate key | Customer ID |
| Alternate key | Candidate key not chosen as primary | Business-unique email |
| Composite key | Key containing several columns | `(order_id,line_number)` |
| Foreign key | Enforced reference to a suitable unique/primary key | Order references customer |
| `UNIQUE` | Reject duplicate key values under engine-specific NULL/collation rules | Unique external request ID |
| `CHECK` | Enforce a condition for each row | Quantity must be nonnegative |
| `NOT NULL` | Reject missing values | Required account ID |
| `DEFAULT` | Supply a value when a field is omitted | Creation timestamp |

```sql
CREATE TABLE customers (
    customer_id BIGINT PRIMARY KEY,
    email VARCHAR(320) NOT NULL UNIQUE,
    full_name VARCHAR(200) NOT NULL
);

CREATE TABLE orders (
    order_id BIGINT PRIMARY KEY,
    customer_id BIGINT NOT NULL,
    total_amount DECIMAL(12,2) NOT NULL CHECK (total_amount >= 0),
    created_at TIMESTAMP NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id)
);
```

- Logical primary key, uniqueness enforcement and physical clustering are different concepts.
- Index referencing foreign-key columns when joins/deletes need them; PostgreSQL does not create that index automatically. InnoDB requires a supporting index and may create it.
- `CHECK` normally accepts TRUE or UNKNOWN; combine it with `NOT NULL` when missing values are invalid.
- Foreign keys need explicit delete/update policy: reject, cascade or set NULL where supported. Cascades can touch many rows and hold many locks.
- Use exact `DECIMAL` or carefully defined integer minor units for money; binary floating point is unsuitable for exact monetary invariants.
- Timestamp/time-zone semantics differ. Define the stored instant, time zone and display rules; do not rely on session defaults.

### 2.1 `NULL`, character types and collation

`NULL` represents unknown, absent or inapplicable data. Predicates have three outcomes: TRUE, FALSE and UNKNOWN. `WHERE` keeps only TRUE.

- Test missing data with `IS NULL`, not `= NULL`.
- `COUNT(*)` counts rows; `COUNT(column)` excludes NULL values.
- `NOT IN` can return UNKNOWN if its input contains NULL. Prefer `NOT EXISTS` for a null-safe anti-join.
- `SUM` over no matching rows is NULL; use `COALESCE` only when zero is the correct business meaning.
- `CHAR(n)` has fixed-length semantics with engine-specific padding. `VARCHAR(n)` stores variable-length strings subject to a length limit.
- Neither type is universally faster. Encoding, collation, row format and actual lengths determine bytes and comparison costs.
- Collation controls sorting and equality: case-insensitive uniqueness may treat `Sam` and `sam` as duplicates.
- Do not store independently queried phone numbers as a comma-separated string.

## 3. SQL Query Building Blocks

| Category | Purpose | Statements |
|---|---|---|
| DDL | Define objects | `CREATE`, `ALTER`, `DROP`, `TRUNCATE` |
| DML | Change rows | `INSERT`, `UPDATE`, `DELETE`; `MERGE` where supported |
| DQL | Common teaching label for retrieval | `SELECT` |
| DCL | Authorization | `GRANT`, `REVOKE` |
| TCL | Transaction boundaries | `BEGIN`/`START TRANSACTION`, `COMMIT`, `ROLLBACK`, `SAVEPOINT` |

Logical query sequence:

```text
FROM / JOIN / ON -> WHERE -> GROUP BY -> HAVING
-> window calculations -> SELECT / DISTINCT -> ORDER BY -> LIMIT / FETCH
```

This is a reasoning model. The optimizer may reorder physical work while preserving semantics.

- `WHERE` filters rows before grouping; `HAVING` filters groups.
- CTEs and subqueries structure logic; a CTE is not automatically a cached result or an optimization barrier.
- `UNION` removes duplicates; `UNION ALL` preserves them and avoids duplicate-elimination work.
- Window functions retain rows: `ROW_NUMBER` numbers rows, `RANK` leaves gaps after ties, `DENSE_RANK` does not.
- Specify a window frame for cumulative totals; default peer-sensitive frames can surprise you.

```sql
SELECT customer_id, COUNT(*) AS order_count,
       SUM(total_amount) AS lifetime_value
FROM orders
WHERE created_at >= '2026-01-01 00:00:00'
GROUP BY customer_id
HAVING SUM(total_amount) > 10000
ORDER BY lifetime_value DESC, customer_id;
```

### 3.1 Joins with a small working example

Let A have keys `{1,2,3}` and B have `{1,2,4}`, with one row per key.

| Join | Result keys |
|---|---|
| Inner | 1, 2 |
| Left outer | 1, 2, 3; B values are NULL for 3 |
| Right outer | 1, 2, 4; A values are NULL for 4 |
| Full outer | 1, 2, 3, 4; unmatched values are NULL |
| Cross | 3 x 3 = 9 combinations |
| Self | Same table under two aliases, such as employee/manager |

- Join multiplicity matters: two A rows and three B rows with one matching key produce six rows.
- Filtering the nullable side of an outer join in `WHERE` can remove unmatched rows. Put match restrictions in `ON` when left rows must survive.
- MySQL 8 has no native `FULL OUTER JOIN`; emulate deliberately without double-counting matched rows.
- Semi-join answers “does a match exist?” without returning every match; anti-join answers “does no match exist?”

```sql
SELECT c.customer_id, c.full_name
FROM customers AS c
WHERE NOT EXISTS (
    SELECT 1 FROM orders AS o
    WHERE o.customer_id = c.customer_id
);
```

### 3.2 Window example

```sql
WITH ranked AS (
    SELECT order_id, customer_id, created_at,
           ROW_NUMBER() OVER (
               PARTITION BY customer_id
               ORDER BY created_at DESC, order_id DESC
           ) AS rn
    FROM orders
)
SELECT order_id, customer_id, created_at
FROM ranked
WHERE rn <= 2;
```

This returns at most two orders per customer. `order_id` breaks timestamp ties; use ranking by timestamp alone only if ties should all qualify.

### 3.3 Views: stored SQL, not stored rows

```sql
CREATE VIEW high_value_orders AS
SELECT order_id, customer_id, total_amount
FROM orders
WHERE total_amount >= 1000;

SELECT order_id
FROM high_value_orders
WHERE customer_id = 42;
```

- The catalog stores the view definition. Query rewriting normally expands it into the outer query, allowing eligible predicates to reach base tables.
- Index the underlying tables; an ordinary view does not have independent stored rows or indexes.
- Use views for stable interfaces, projections and controlled access. Nested views can hide joins, predicates and accidental fan-out.
- Simple views may be updatable; joins, aggregates, DISTINCT and other features often restrict updates. Rules differ by engine.
- `WITH CHECK OPTION` on an updatable view prevents writes through it from moving rows outside its predicate; it is not protection against every direct base-table write.
- Security depends on invoker/owner rules, grants, row-level policies and security-barrier behavior. A WHERE clause alone is not a universal tenant-isolation boundary.
- Changing the view's columns can break clients and dependent objects. Treat it as a versioned schema interface.

### 3.4 Materialized views: stored results with a freshness contract

- Store a computed result separately; reads can avoid repeating joins/aggregates and may use indexes on that stored result.
- Refresh rebuilds or incrementally maintains data, depending on the product. PostgreSQL materialized views normally require explicit refresh rather than automatic per-write maintenance.
- PostgreSQL concurrent refresh requires an eligible unique index and an already populated view; it still consumes work, space and synchronization.
- Example: store daily order totals for reporting. A new order does not appear until the chosen maintenance/refresh path completes.
- SQL Server indexed views have a different maintenance model and restrictions. MySQL has no equivalent built-in general materialized-view object.
- A summary table maintained by application/CDC is another option. Define deletions, retries, late events, reconciliation and rebuild.
- Refresh lag, source transaction snapshot and query latency are separate metrics.

### 3.5 Triggers: implicit work inside the write path

```text
Write statement -> BEFORE logic where supported -> base-row change
-> AFTER logic / deferred constraint logic as applicable
-> transaction commit or rollback
```

- Triggers run on specified events: INSERT, UPDATE, DELETE, and additional engine-specific events.
- **Row-level:** one invocation per affected row. **Statement-level:** one per statement, including zero-row statements where supported.
- **BEFORE:** validate/transform or reject the operation. **AFTER:** audit/derive state after the change, but not automatically after COMMIT.
- **INSTEAD OF:** replace an operation, commonly on a view where supported.
- PostgreSQL supports row and statement triggers; MySQL table DML triggers are row-level. Trigger order, transition tables and recursion rules vary.
- Prefer declarative CHECK/UNIQUE/FOREIGN KEY constraints when they express the rule. Triggers add hidden statements, locks, logs and failure paths.
- Ordinary transactional trigger writes roll back with the initiating transaction. External network effects do not become rollback-safe.
- Multi-row updates can fire thousands of row triggers; recursive cross-table triggers can deadlock or loop.

PostgreSQL audit example:

```sql
CREATE TABLE order_amount_audit (
    order_id BIGINT NOT NULL,
    old_amount NUMERIC(12,2),
    new_amount NUMERIC(12,2),
    changed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE FUNCTION audit_order_amount() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO order_amount_audit(order_id, old_amount, new_amount)
    VALUES (NEW.order_id, OLD.total_amount, NEW.total_amount);
    RETURN NEW;
END;
$$;

CREATE TRIGGER orders_amount_changed
AFTER UPDATE OF total_amount ON orders
FOR EACH ROW
WHEN (OLD.total_amount IS DISTINCT FROM NEW.total_amount)
EXECUTE FUNCTION audit_order_amount();
```

Updating 100 genuinely changed rows produces 100 audit rows in the same transaction. Rolling it back removes both changes and audit rows. An AFTER row trigger's returned row is not used to replace the base row.

### 3.6 Functions: reusable expressions or row sets

PostgreSQL pure calculation:

```sql
CREATE FUNCTION net_amount(amount NUMERIC, tax NUMERIC)
RETURNS NUMERIC
LANGUAGE SQL IMMUTABLE STRICT
AS 'SELECT amount - tax';

SELECT net_amount(120, 20);
```

- A scalar function returns a value; table/set-returning functions return rows where supported.
- Built-ins and user-defined functions can appear in expressions. Many procedural UDFs can hide per-row SQL calls and inhibit optimization.
- PostgreSQL volatility: IMMUTABLE has the same result for the same inputs; STABLE has statement-level stability; VOLATILE may change on each evaluation.
- Do not declare a table lookup/time-dependent calculation IMMUTABLE merely to permit an index. Incorrect declarations can cache/fold incorrect results.
- STRICT returns NULL when any argument is NULL; it is not an input validator.
- Function privileges, owner/invoker mode and object-name resolution matter. Privileged routines need a safe search path and narrowly scoped permissions.
- Function inlining, parallel safety and expression-index support are engine-specific. Function calls are not guaranteed to execute in textual order.

### 3.7 Procedures: explicit server-side operations

PostgreSQL example; assumes the accounts table used in the transaction sheet:

```sql
CREATE PROCEDURE add_credit(p_account_id BIGINT, p_amount NUMERIC)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'credit amount must be positive';
    END IF;
    UPDATE accounts
    SET balance = balance + p_amount
    WHERE account_id = p_account_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'account not found';
    END IF;
END;
$$;

CALL add_credit(20, 100);
```

- A procedure is invoked as an operation, commonly with CALL; it can return output parameters/result sets according to the engine.
- A function is callable as an expression; a procedure is not an ordinary SELECT expression.
- Transaction-control permission differs: PostgreSQL functions cannot commit/roll back; procedures can only in permitted CALL contexts and with applicable restrictions.
- This example leaves transaction control to its caller. It is not a complete financial workflow: authorization, currency, ledger and idempotency still need design.
- Procedures reduce round trips and centralize access, but do not automatically make internal queries fast or a multi-system workflow atomic.
- Version routines and dependent schemas together. Inspect each internal query plan, locking order and transaction duration.

### 3.8 Related database objects

| Object | Role | Interview trap |
|---|---|---|
| Sequence/identity | Generate identifiers | Values can have gaps and need not match commit order |
| Generated/computed column | Derive a field from an expression | Stored/virtual forms, permitted expressions and indexability vary |
| Temporary table | Store intermediate rows for a session/transaction | Pool reuse, lifetime, indexing and cleanup matter |
| CTE | Name a query expression | Not inherently persistent, materialized or cached |
| Cursor | Iterate rows | Row-by-row work often costs more than set-based SQL |
| Constraint | Declaratively enforce an invariant | Cross-row rules may need more than CHECK |

## 4. Relational Modeling and Normalization

Begin with entities, relationships, business invariants and actual queries. Normalize facts to avoid insert, update and delete anomalies; then add physical indexes and measured denormalization.

### 4.1 Relationships

- **One-to-one:** customer and private profile; combine if lifecycle/access match, or use a separate table with a unique customer foreign key.
- **One-to-many:** customer owns orders; put `customer_id` on orders and index it for customer history.
- **Many-to-many:** students enroll in classes; an enrollment table with key `(student_id,class_id)` references both parents. Add reverse-order indexing for class rosters.
- Store an order's agreed shipping address/price as a historical fact, not merely as a live reference to a customer's current address/catalog price.

### 4.2 Normal forms: correct definitions and examples

A functional dependency `X -> Y` means equal X values must imply equal Y values under the business rules. Sample rows alone cannot establish it.

| Form | Rule | Example and correction |
|---|---|---|
| 1NF | One value from a defined domain per attribute; no repeating groups | Separate independently queried customer phone numbers into rows |
| 2NF | 1NF; no non-prime attribute depends on only part of any candidate key | In `(order_id,product_id,product_name,quantity)`, move `product_name` to products |
| 3NF | For each nontrivial `X -> A`, X is a superkey or A is prime | Move `sales_rep_name` out of orders when `sales_rep_id -> sales_rep_name` |
| BCNF | Every determinant of a nontrivial functional dependency is a superkey | Instructor determines course but not student assignment |
| 4NF | Every determinant of a nontrivial multivalued dependency is a superkey | Independent student courses and hobbies belong in separate tables |
| 5NF | Every nontrivial join dependency is implied by candidate keys | Decompose supplier/part/project only if business rules permit lossless reconstruction |

Prime means belonging to at least one candidate key.

- The common “no transitive dependency” explanation is useful for 3NF, but its formal rule handles overlapping candidate keys more precisely.
- If **all** candidate keys are single-column, partial-key dependency cannot arise. One single-column primary key does not rule out a composite alternate candidate key.
- BCNF example: `(student,course) -> instructor` and `instructor -> course`. Candidate keys are `(student,course)` and `(student,instructor)`. The instructor/course dependency violates BCNF because instructor alone is not a superkey.
- Decompose to `instructor_courses(instructor,course)` and `student_instructors(student,instructor)`. The join is lossless under these dependencies, but enforcing “one instructor per student/course” may require extra coordination.
- 4NF example: two independent courses x two hobbies produce four redundant combinations; separate the two lists.
- 5NF example: pairwise supplier/part, supplier/project and part/project relations reconstruct triples only when the domain explicitly says every compatible pairwise combination is valid. Otherwise the join invents deliveries.
- Always assess **lossless join** and **dependency preservation**. More tables are not automatically a better design.

### 4.3 Deliberate denormalization

- Use summary tables, materialized views or endpoint-specific projections for repeated expensive joins/aggregates.
- Keep ownership of the underlying fact clear. Define refresh lag, idempotent updates, delete handling, reconciliation and rebuild.
- Extra copies increase storage, index maintenance and write amplification.
- Star schemas use fact tables and dimensions for analytics; they are not a replacement for every transactional schema.

## 5. SQL vs NoSQL: Choose Mechanisms, Not Labels

| Decision | Relational approach | Non-relational approach |
|---|---|---|
| Relationships | Joins and foreign keys are first-class | Often embed/denormalize; joins vary |
| Transaction boundary | Multi-row/table ACID commonly supported | Scope differs; some support multi-document/item ACID |
| Schema | Explicit types/constraints; JSON also possible | Flexible shape still needs modeling and validation |
| Read path | Flexible predicates and cost-based plans | Often designed around keys/aggregate boundaries |
| Scale | Scale-up, replicas, partitions, shards, distributed SQL | Many products integrate shared-nothing partitioning |
| Consistency | Isolation plus replication/read-routing choices | Product/API/region-specific guarantees |
| Cost | Indexes, joins, licenses, capacity and operations | Replication, denormalization, indexes, capacity and operations |

- Payments/ledgers usually favor explicit transactional invariants.
- Telemetry often favors bounded key-based append/read paths.
- Catalogs may fit either SQL or documents; compare nesting, search, update scope and schema evolution.
- NoSQL is not “no schema,” “no transactions,” “cheap,” or “always faster.”
- SQL does not imply single-node storage; horizontal write scale requires a placement/coordination design.
- BASE means Basically Available, Soft state, Eventually consistent. It is a teaching shorthand, not a universal guarantee or the opposite of every ACID system.

## 6. Application Integration: ORM, MVC and TDD

- **Active Record:** model instances hold data and persistence methods such as `save`; often convenient for CRUD.
- **Data Mapper:** domain entities are separated from repositories/mappers that translate rows and issue SQL.
- Real frameworks mix patterns; TypeORM offers both, and mapping decorators may keep entities aware of persistence metadata.
- ORMs do not replace SQL expertise. Inspect generated queries, projections, joins, transaction scope and lazy loading.
- N+1: one query for 100 orders plus 100 customer queries = 101 round trips. Use bounded batch-fetching/eager loading or a join, while checking join multiplication.
- Use parameterized values; allowlist dynamic identifiers. ORM/raw-SQL escape hatches can still introduce injection.
- MVC separates model/domain behavior, presentation and request coordination. It is not a database storage architecture.
- Keep transaction boundaries in a deliberate service/data-access layer, not scattered through views/controllers.
- TDD cycle: failing behavior test -> implementation -> refactor. Test rollback, constraints, NULLs, duplicates, date boundaries, concurrency, retries and migrations.
- Use the real database engine for critical locking/isolation tests; an in-memory substitute cannot prove production semantics.

## 7. Hard Gotchas

- A transaction does not invent missing business invariants; constrain or explicitly validate them.
- `CHECK (amount >= 0)` alone does not reject NULL.
- A left join followed by `WHERE right.status='OPEN'` removes unmatched left rows.
- Joining two many-side tables before aggregation can inflate counts/sums.
- 2NF is about partial candidate-key dependency, not simply moving customer details out of orders.
- Normalization requires stated dependencies; arbitrary decomposition can lose facts or create spurious rows.
- `CHAR` is not inherently faster, and a primary key is not universally a clustered index.
- An AFTER trigger is not an after-commit hook; its work can still fail or roll back the write.
- A view is not a cached result, and a materialized view is not automatically fresh.
- A procedure is not automatically one transaction; the caller and internal transaction statements determine boundaries.

## 8. Staff-Level Interview Sound Bites

- "SQL is the interface; the engine determines storage, isolation and distribution."
- "Normalize ownership of facts, then denormalize a measured read path with an explicit repair story."
- "I choose a database from invariants, transaction locality and access patterns, not SQL-versus-NoSQL slogans."
- "Query correctness includes NULL semantics, duplicates, tie handling and deterministic ordering."

## 9. Quick Reference

| Need | Recall |
|---|---|
| Missing value | `IS NULL`; UNKNOWN is not retained by WHERE |
| Count rows versus values | `COUNT(*)` versus `COUNT(column)` |
| Existence without multiplication | `EXISTS` / `NOT EXISTS` |
| Top N per group | Window ranking with explicit tie policy |
| Relationship uniqueness | Primary/unique key on the intended business scope |
| Formal schema review | Candidate keys, dependencies, lossless join, dependency preservation |
| SQL dialect | Verify syntax, NULL/collation rules and DDL transactions for the target engine |
