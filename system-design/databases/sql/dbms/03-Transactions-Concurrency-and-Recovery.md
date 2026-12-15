# SQL: Transactions, Concurrency and Recovery

## 1. Mental Model: Correctness Before Throughput

A transaction groups related database changes. Concurrency control determines which interleavings may commit; recovery preserves committed work and removes or hides incomplete work after failure.

| ACID property | Meaning | Transfer example |
|---|---|---|
| Atomicity | All changes commit or none do | Debit and credit succeed together |
| Consistency | Declared constraints and implemented invariants hold | No unauthorized overdraft; correct currency and ledger balance |
| Isolation | Concurrent effects obey the chosen isolation contract | No lost balance update |
| Durability | Successful commit survives the configured failure model | Transfer remains after supported crash recovery |

- ACID consistency is about valid state. CAP consistency is about distributed observation/real-time ordering.
- A transaction does not automatically prevent overdrafts or ensure an external payment API succeeds.
- Serializable is stronger than common default isolation. ACID does not mean every transaction behaves as if alone.
- Durability depends on log-flush settings, storage behavior and replication acknowledgement; specify which failures are tolerated.

## 2. Transaction Boundaries and Worked Examples

### 2.1 Safe bank-transfer sequence

Initial balances: account 10 = 500, account 20 = 300. Transfer 100 should leave 400 and 400, preserving total 800.

```text
BEGIN
-> claim unique request ID in the same transaction
-> lock both accounts in ascending account-ID order
-> validate existence, authorization, currency and amount
-> conditionally debit source, requiring one affected row
-> credit destination, requiring one affected row
-> write ledger records and final request outcome
-> COMMIT
```

Core SQL after validation/locking, supported by PostgreSQL and MySQL/InnoDB:

```sql
BEGIN;

SELECT account_id, balance
FROM accounts
WHERE account_id IN (10, 20)
ORDER BY account_id
FOR UPDATE;

UPDATE accounts
SET balance = balance - 100
WHERE account_id = 10 AND balance >= 100;

UPDATE accounts
SET balance = balance + 100
WHERE account_id = 20;

COMMIT;
```

This is a transaction skeleton: application must require both accounts and one affected row per update, and issue `ROLLBACK` instead of continuing on any failure. Use consistent explicit lock acquisition throughout the application; do not assume SQL presentation alone proves every plan acquires locks in that order.

- A missing destination must roll back the debit.
- A statement failure does not have identical transaction-abort semantics across engines.
- `SAVEPOINT` permits partial rollback where supported; it is not an independently durable commit.
- Keep network calls/user interaction outside locked transactions.

### 2.2 Atomic inventory decrement and optimistic versioning

```sql
UPDATE inventory
SET quantity = quantity - 1, version = version + 1
WHERE product_id = 100
  AND quantity > 0
  AND version = 42;
```

- Exactly one affected row means the expected version and stock condition matched.
- Zero means stale version, missing item or unavailable stock; re-read and distinguish the cause.
- A database-side `quantity = quantity - 1` avoids the client read-then-overwrite lost-update pattern.
- Business rules spanning several rows still need locking/serialization or another invariant-preserving design.

### 2.3 Unknown commit outcome

```text
Client sends COMMIT -> server commits -> response is lost
-> client times out, but outcome is unknown
-> reconnect -> look up unique request ID
-> return recorded result or retry the same logical operation safely
```

An idempotency record must commit atomically with business changes. Reusing the same key with a different payload must be rejected. A new key for each retry defeats deduplication.

## 3. Concurrency Anomalies and Isolation

| Anomaly | Working example | Typical protection |
|---|---|---|
| Dirty/temporary read | Read an uncommitted balance later rolled back | No-dirty-read isolation |
| Non-repeatable read | Same row changes between statements | Stable snapshot or appropriate locks |
| Phantom | Predicate's matching row set changes | Snapshot/serializable rules depending on engine |
| Lost update | Two clients read 10 and each writes 11 | Atomic update, version check or locking |
| Write skew | Two doctors each see another on duty and both go off duty | Serializable or explicit shared-invariant locking |
| Incorrect summary | Aggregate mixes incompatible states across statements | One suitable snapshot/transaction |

### 3.1 Isolation levels and product differences

| Level | General idea | Caveat |
|---|---|---|
| Read Uncommitted | May permit uncommitted reads | PostgreSQL maps it to Read Committed |
| Read Committed | Prevents dirty reads; statement views can differ | Snapshot/locking implementation varies |
| Repeatable Read | Protects repeated observations | Not universally serializable or phantom-free |
| Serializable | Equivalent to some serial transaction order | May abort/retry or block |

- PostgreSQL default is Read Committed: each ordinary statement gets a new snapshot.
- PostgreSQL Repeatable Read uses a stable transaction snapshot and prevents phantoms, but write skew can remain.
- PostgreSQL Serializable adds dependency tracking/Serializable Snapshot Isolation; predicate tracking is not simply a blocking range lock.
- InnoDB default is Repeatable Read. Ordinary consistent reads and locking/current reads differ; next-key/gap locking depends on operation and isolation.
- SQL Server Read Committed may use locks or row-versioned reads according to configuration. Snapshot isolation is a separate setting/level.
- Serializable does not automatically mean strict serializability across regions; state whether real-time ordering is required.

### 3.2 Write-skew example

```text
Initially: doctor A on duty, doctor B on duty.
T1 snapshot sees B on -> turns A off.
T2 snapshot sees A on -> turns B off.
Different rows updated -> both can commit under snapshot isolation.
Final state: no doctor on duty, violating the invariant.
```

Protect the invariant with serializable transactions and full retries, or a shared guard row/predicate locking design. Row-level checks on each doctor do not enforce a cross-row minimum.

## 4. Locking, Schedules and Deadlocks

### 4.1 Lock modes versus internal latches

- **Shared (S):** compatible readers; conflicts with exclusive access.
- **Exclusive (X):** protects conflicting writes.
- **Intent locks:** announce lower-level locks so table/page/row locking can coexist.
- **Range/gap/predicate mechanisms:** protect absence/ranges or detect predicate conflicts as the engine requires.
- Granularity trades concurrency for overhead. Lock escalation exists in some systems, not universally.
- Latches protect short page/tree operations, not transaction isolation.

Compatibility intuition for one locked resource:

| Existing lock | Request S | Request X |
|---|---|---|
| S | Usually compatible | Wait/conflict |
| X | Wait/conflict | Wait/conflict |

MVCC ordinary reads can bypass these logical read-lock interactions using older versions; they still need internal latches.

- A row lock protects an existing record. “No row found” may require range/gap coordination or serializable predicate tracking to protect absence.
- InnoDB next-key locks combine a record lock with its preceding gap for relevant locking scans; unique point lookups and isolation settings can change the range locked.
- PostgreSQL Serializable tracks read dependencies and aborts dangerous histories rather than simply blocking every insert into a read predicate.
- Missing indexes can make a modifying statement inspect/lock many more rows or ranges than expected. Verify the actual access path.
- Foreign-key checks, unique inserts and DDL can introduce locks that are absent from the application's visible UPDATE list.

### 4.2 Two-phase locking and schedule correctness

```text
Growing phase: acquire locks, release none.
Shrinking phase: release locks, acquire no new ones.
```

| Protocol | Rule |
|---|---|
| Basic 2PL | Growing then shrinking; conflict-serializable but can deadlock |
| Strict 2PL | Keep exclusive locks until commit/rollback |
| Rigorous 2PL | Keep shared and exclusive locks until completion |
| Conservative/static 2PL | Acquire all needed locks before starting; avoids deadlocks but needs advance knowledge |

- **Recoverable schedule:** a reader does not commit before a writer whose value it read commits.
- **Cascadeless schedule:** read only committed values, avoiding cascading rollback.
- **Strict schedule:** no other transaction reads or overwrites an uncommitted write.
- Strict 2PL prevents unsafe exposure of uncommitted writes; strictness and serializability are different properties.

### 4.3 Two graphs that answer different questions

- **Precedence graph:** edge T1 -> T2 for conflicting read/write operations ordered that way. Cycle means not conflict-serializable.
- **Wait-for graph:** edge T1 -> T2 when T1 waits for a lock held by T2. Cycle means deadlock.
- Conflict serializability is not the same as view serializability; an acyclic precedence graph is a practical sufficient test for the former.

### 4.4 Detection, prevention and starvation

```text
T1 holds account 10 -> waits for account 20.
T2 holds account 20 -> waits for account 10.
Cycle -> choose victim -> roll back -> retry full transaction.
```

| Technique | Mechanism |
|---|---|
| Detection | Find wait-for cycles and choose a victim |
| Wait-die | Older waits for younger; younger aborts when requesting older's resource |
| Wound-wait | Older aborts younger holder; younger waits for older |
| Design prevention | Consistent lock order, short transactions, bounded work |
| Conservative locking | Reserve all resources first |

- These timestamp policies are textbook protocols, not claims that PostgreSQL/MySQL implement them.
- Retaining age across retries can reduce starvation in timestamp schemes.
- Victim selection can consider priority, work done or rollback cost. FCFS/aging can help fairness but may reduce throughput.
- Lock timeout is not proof of a deadlock; one long holder can block many transactions without a cycle.
- Retries need bounded exponential backoff, jitter, deadlines and safe external effects.

## 5. MVCC, Timestamp Ordering and OCC

### 5.1 MVCC mechanism

```text
Writer creates V2 while older snapshot still sees V1.
Commit makes V2 eligible for newer snapshots.
Cleanup removes V1 only when no relevant snapshot needs it.
```

- MVCC uses transaction/version metadata to decide visibility; it does not mean "no locks."
- Writers can block writers. Uniqueness checks, DDL and serializable validation still coordinate.
- InnoDB reconstructs older versions through undo; PostgreSQL stores tuple versions in heap pages.
- Long transactions pin old versions: undo history grows in InnoDB; dead tuples/bloat accumulate in PostgreSQL.
- PostgreSQL `VACUUM` reclaims reusable space and handles visibility/freeze needs; ordinary vacuum does not generally shrink files to minimum size.
- `ANALYZE` collects planner statistics; it is not equivalent to vacuum.
- PostgreSQL transaction-ID freezing prevents wraparound hazards; monitor age and autovacuum progress, not only disk size.

Visibility is more than comparing one timestamp:

- PostgreSQL snapshots track transaction boundaries and transactions in progress. Tuple transaction IDs plus commit/abort status determine eligibility; your own transaction's changes have special command-level rules.
- PostgreSQL tuple `xmax` can represent a row lock as well as deletion/update state. A nonzero value does not by itself prove the tuple is invisible.
- InnoDB consistent reads use a read view and undo links to reconstruct an eligible earlier record; a locking/current read can use different visibility rules.
- An old index entry is not proof that its row version is visible. Index lookup and MVCC visibility validation are distinct responsibilities.

```text
Committed V1: balance 500.
Reader R's Repeatable Read snapshot is established while writer W is active.
W creates V2: balance 400 -> commits.
R's repeated ordinary read still sees V1 under its snapshot.
A new eligible Read Committed statement sees V2.
R ends -> old-version reclamation may advance when other requirements permit.
```

This is a conceptual ordinary-read example, not a promise that locking reads or every engine's Repeatable Read use identical rules.

### 5.2 Timestamp ordering and optimistic validation

- Basic timestamp ordering records read/write timestamps and rejects operations violating the chosen order.
- It can avoid lock-wait deadlocks but cause aborts/starvation under contention.
- OCC often has read/work, validation and write phases. Validation rejects conflicting histories before commit.
- A version-column compare-and-swap is useful application-level OCC; it does not validate arbitrary predicate reads automatically.
- High-contention rows can make optimistic retry storms worse than explicit coordination.

## 6. Write Lifecycle, Logs and Crash Recovery

### 6.1 General write and commit sequence

```text
Parse/plan write -> locate visible/current rows
-> acquire required locks / check constraints
-> update pages and index entries in memory
-> generate recovery and version information
-> COMMIT: durable log through commit point
-> required replica acknowledgement, if configured
-> return success
-> background page flush / checkpoint / version cleanup
```

The page/log operations interleave internally. The critical invariant is write-ahead durability, not one rigid micro-operation order.

### 6.2 WAL, redo, undo and checkpoints

- **WAL rule:** relevant log records must reach durable storage before corresponding dirty pages are flushed durably.
- **Durable commit:** log through the commit point is flushed when the configured durability policy requires it; every data page need not be flushed at commit.
- **Redo:** reapply changes missing from data files after crash.
- **Undo:** reverse incomplete changes or reconstruct old versions where the engine uses it.
- **Checkpoint:** establishes recovery progress and coordinates flushing; not a backup and not necessarily a stop-the-world event.
- **Group commit:** amortizes log-flush cost across transactions without removing each transaction's durability requirement.
- **Steal/no-force:** pages may be flushed before commit, and committed pages need not all be flushed at commit. Recovery must handle both incomplete changes and missing committed page writes.
- ARIES is a classic analysis -> redo -> undo recovery design using log sequence numbers and compensation records. Do not assume every engine implements ARIES exactly.
- PostgreSQL crash recovery replays WAL and uses transaction visibility to hide aborted/incomplete versions; it does not run generic InnoDB-style undo for every uncommitted tuple.
- Media loss needs backups plus archived logs; local WAL alone cannot recover a lost disk containing both data and logs.

Page/log sequence example:

```text
Page's latest change LSN = 120.
Durable log only reaches LSN 110.
-> do not durably flush that changed page yet.
Flush log through 120 -> page may now be flushed safely.
Transaction COMMIT at 130 -> durable-commit acknowledgement waits for 130
when the configured policy requires it.
```

- A page LSN helps recovery determine whether a redo change is already reflected on the page.
- ARIES analysis rebuilds active-transaction/dirty-page state; redo repeats relevant history, including incomplete work; undo reverses losers and logs compensation so another crash can resume safely.
- Checkpoints reduce the search/replay starting point but do not necessarily eliminate every older dirty-page dependency.
- Torn-page protection/checksums address different problems: a checksum detects corruption; a safe copy/full-page image can help recover it.
- COMMIT, index updates, triggers and recovery logs are one coordinated engine path; none is “just updating an in-memory row.”

### 6.3 MySQL/InnoDB internals

| Component | Purpose |
|---|---|
| Buffer pool | Cache clustered/secondary pages |
| Redo log | Crash-recover page changes |
| Undo | Rollback and old-version reconstruction |
| Binary log | Server-level replication/PITR change log; not identical to redo |
| Doublewrite | Recover torn page writes using a safe intermediate copy |
| Change buffer | Defer eligible secondary-index changes; availability/defaults vary |
| Adaptive hash index | Optional adaptive lookup acceleration; not the durable base structure |
| Tablespaces | Persist data/index pages |

- MySQL coordinates InnoDB commit with binlog state so recovery and replication agree; two logs have different roles.
- `innodb_flush_log_at_trx_commit=1` and `sync_binlog=1` are common durable-commit choices. Still validate storage and failover guarantees.
- Less strict settings can lose recently acknowledged changes on relevant failures; do not describe them as a free performance win.
- Undo purge, checkpoint pressure and page flushing continue after foreground writes fall.

### 6.4 PostgreSQL internals

- Heap/index changes generate WAL; committed tuples become visible to eligible snapshots.
- `shared_buffers` plus OS cache support reads; WAL writer, checkpointer and background maintenance handle ongoing work.
- `synchronous_commit` changes acknowledgement policy; `fsync` and full-page-write protections matter for crash safety.
- Disabling `fsync` can risk corruption, not merely a small recent-data-loss window.
- Replication slots can retain WAL until consumers advance; a dead consumer can fill disk.
- Physical streaming replication copies WAL; logical decoding exposes selected logical changes with its own slot/retention requirements.

### 6.5 Crash example

```text
Data page on disk: balance 500.
Memory page: balance 400.
Durable WAL contains update and committed transaction.
Crash before page flush -> replay restores 400.

No durable commit record:
engine treats transaction as incomplete; rollback/visibility rules
prevent the debit becoming a committed transfer.
```

## 7. Hard Gotchas

- Serializable may abort perfectly valid individual transactions because their combined history is unsafe.
- Snapshot isolation prevents many read anomalies but can permit write skew.
- MVCC reads do not eliminate write locks or version-cleanup pressure.
- COMMIT timeout is an unknown outcome, not proof of rollback.
- WAL, redo, undo and binlog serve different roles.
- Checkpoint, replication and backup are not substitutes for one another.
- External effects are not automatically rolled back with SQL.

## 8. Staff-Level Interview Sound Bites

- "I define the invariant first, then choose atomic predicates, locks or serializable validation to protect it."
- "WAL lets a durable log substitute for flushing every changed data page at commit."
- "Retries are part of the transaction contract, especially for deadlocks, serialization conflicts and unknown commits."
- "MVCC trades read blocking for version retention and cleanup work."

## 9. Quick Reference

| Need | Recall |
|---|---|
| Prevent read-then-overwrite | Atomic expression or version predicate |
| Multi-row invariant | Appropriate locks, guard row or serializable execution |
| Deadlock evidence | Wait-for cycle; retry entire transaction |
| Snapshot pressure | Long transactions, oldest snapshot, dead tuples/undo history |
| Durable commit | Log-flush + storage + configured replica acknowledgement |
| Default isolation | PostgreSQL Read Committed; InnoDB Repeatable Read; verify actual session |
| Recovery algorithm | Engine-specific; textbook ARIES is a foundation, not a universal implementation |
