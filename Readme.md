# Advanced PostgreSQL Banking Fraud Detection System

A robust, trigger-based fraud detection engine built directly into the PostgreSQL database layer. This project demonstrates advanced SQL concepts including real-time risk scoring, automated account freezing, JSONB audit logging, and materialized views for Business Intelligence (BI) reporting.

## 📌 Project Overview

This system evaluates banking transactions in real-time. Instead of relying on a backend application to calculate fraud, the database itself acts as the primary orchestrator. Using a cascade of `BEFORE` and `AFTER` triggers, it evaluates rules, normalizes currencies, updates account balances, and generates security alerts—all within the safety of ACID-compliant transactions.

### Key Advanced Features Implemented:
* **Real-time Trigger Scoring:** Intercepts `INSERT` operations to calculate risk scores on the fly, handling Bulk Inserts seamlessly.
* **JSONB Audit Logging:** A generic trigger function that captures `OLD` and `NEW` row states across multiple tables into a flexible JSONB structure.
* **Materialized Views:** Daily aggregated reports optimized for BI tools, preventing heavy window-function recalculations on production tables.
* **As-Of Joins:** Historical currency conversion using exact exchange rates effective on the day of the transaction.
* **Microservice Automation:** An external Python/Docker scheduler to refresh materialized views `CONCURRENTLY` without locking read access.

---

## ⚙️ Fraud Scoring Logic

The system utilizes an additive risk-scoring model (max 100 points). If a transaction scores > 30, it is `FLAGGED`. If it scores > 70, it is `DECLINED`. A score of 100 triggers an **immediate account freeze**.

1. **Cross-border Rule (+15 pts):** Merchant country differs from the customer's registered country.
2. **Offshore/High-Risk Rule (+30 pts):** Transaction occurs in a designated high-risk region (e.g., CY, KY, BS).
3. **Nighttime Window (+20 pts):** Transaction occurs between 00:00 and 05:59.
4. **Volume Limit (+25 pts):** Transaction amount exceeds $5,000 (normalized to base USD).
5. **Velocity Rule (+10 pts per tx):** More than 3 transactions from the same account within a rolling 24-hour window.

---

## 📂 Repository Structure

The project is divided into logical SQL modules and Python scripts:

* `tables creation.sql` — Schema definitions, constraints, and base tables.
* `Functions.sql` — Business logic (card masking, currency conversion). And  procedures for state-changing operations (account freezing, alert creation).
* `Triggers.sql` — The core orchestrator (Risk evaluation, Post-processing, Audit).
* `Views.sql` — Real-time BI views using Window Functions and CTEs.
* `materialized view.sql` — Aggregated daily summaries with unique indexes.
* `sample_generator.py` — Python script using `psycopg2.extras` to generate 100k+ realistic test rows via Bulk Inserts.
* `refresh_scheduler.py` — Background daemon to continuously refresh materialized views.

---

## 🚀 Setup & Execution

### Prerequisites
* PostgreSQL 16+
* Python 3.11+
* `psycopg2-binary` library

### Step-by-Step Installation
1. **Initialize the Database:** Run the SQL scripts in numerical order (1 through 7) in your PostgreSQL client (e.g., DBeaver, pgAdmin, or `psql`).
2. **Generate Test Data:**
   Run the Python generator to populate the database with customers, accounts, and 100,000+ evaluated transactions:
   ```bash
   pip install psycopg2-binary
   python sample_generator.py