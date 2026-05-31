-- ============================================================================
-- 1. TRANSACTION RISK EVALUATION (BEFORE INSERT)

CREATE OR REPLACE FUNCTION fn_trg_transactions_before_insert()
RETURNS TRIGGER AS $$
DECLARE
    v_customer_country CHAR(2); -- Stores customer's registration country code
    v_account_status VARCHAR;   -- Stores current account status (ACTIVE/FROZEN)
    v_recent_tx_count INT;      -- Stores transaction count for velocity check
    v_score INT := 0;           -- Accumulated fraud risk score
BEGIN
    -- 1. Initialize default transaction status if missing
    IF NEW.status IS NULL THEN
        NEW.status := 'PENDING';
    END IF;

    -- 2. Fetch critical parameters (avoids RECORD type to prevent allocation overhead)
    SELECT c.country_code, a.status INTO v_customer_country, v_account_status
    FROM accounts a
    JOIN customers c ON a.customer_id = c.customer_id
    WHERE a.account_id = NEW.account_id;

    -- 3. Instant rejection if the account is already frozen
    IF v_account_status = 'FROZEN' THEN
        NEW.status := 'DECLINED';
        NEW.risk_score := 100;
        RETURN NEW; -- Interrupts execution immediately
    END IF;

    -- === FRAUD SCORING RULES ===

    -- Rule 1: Cross-border transaction (Merchant country differs from Customer country)
    IF NEW.merchant_country != v_customer_country THEN
        v_score := v_score + 15;
    END IF;

    -- Rule 2: High-risk offshore country destination
    IF is_high_risk_country(NEW.merchant_country) THEN
        v_score := v_score + 30;
    END IF;

    -- Rule 3: Nighttime activity window (00:00 - 05:59)
    IF EXTRACT(HOUR FROM NEW.transaction_at) BETWEEN 0 AND 5 THEN
        v_score := v_score + 20;
    END IF;

    -- Rule 4: High amount check (Normalized to base USD currency via historical rate)
    IF convert_to_base_usd(NEW.amount, NEW.currency, DATE(NEW.transaction_at)) > 5000 THEN
        v_score := v_score + 25;
    END IF;

    -- Rule 5: Velocity Check (Transaction frequency over the last 24 hours)
    SELECT COUNT(*) INTO v_recent_tx_count
    FROM transactions
    WHERE account_id = NEW.account_id
      AND transaction_at >= NEW.transaction_at - INTERVAL '24 hours';

    IF v_recent_tx_count > 3 THEN
        v_score := v_score + ((v_recent_tx_count - 3) * 10);
    END IF;

    -- Cap final risk score at 100
    IF v_score > 100 THEN v_score := 100; END IF;
    NEW.risk_score := v_score;

    -- 4. Status assignment & instant database-level locking for bulk mutations
    IF NEW.risk_score > 70 THEN
        NEW.status := 'DECLINED';

        -- Immediate account lock to intercept rapid concurrent inserts within the same batch
        IF NEW.risk_score = 100 THEN
            UPDATE accounts SET status = 'FROZEN' WHERE account_id = NEW.account_id;
        END IF;

    ELSIF NEW.risk_score > 30 THEN
        NEW.status := 'FLAGGED';
    ELSE
        NEW.status := 'APPROVED';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_transactions_bi_risk
    BEFORE INSERT ON transactions
    FOR EACH ROW
    EXECUTE FUNCTION fn_trg_transactions_before_insert();


-- ============================================================================
-- 2. TRANSACTION POST-PROCESSING ORCHESTRATOR (AFTER INSERT OR UPDATE)
-- ============================================================================
-- Once a transaction has been assigned an ID and recorded, this trigger
-- creates an alert (if flagged), updates balance (if approved), and logs history.

CREATE OR REPLACE FUNCTION fn_trg_transactions_after_save()
RETURNS TRIGGER AS $$
DECLARE
    v_account_status VARCHAR;
BEGIN
    -- Action 1: Logging status history
    IF (TG_OP = 'INSERT') OR (OLD.status IS DISTINCT FROM NEW.status) THEN
        INSERT INTO transaction_status_history (transaction_id, old_status, new_status, changed_by)
        VALUES (
            NEW.transaction_id,
            CASE WHEN TG_OP = 'UPDATE' THEN OLD.status ELSE NULL END,
            NEW.status,
            'SYSTEM_TRIGGER'
        );
    END IF;

    -- Action 2: Create new fraud alert
    IF (TG_OP = 'INSERT' AND NEW.status IN ('DECLINED', 'FLAGGED'))
       OR (TG_OP = 'UPDATE' AND NEW.status IN ('DECLINED', 'FLAGGED') AND OLD.status != NEW.status) THEN

        CALL create_fraud_alert(
            NEW.transaction_id,
            'Automated trigger detection. Risk score: ' || NEW.risk_score,
            NEW.risk_score
        );
    END IF;

    -- Action 3: Update account balance when status becomes APPROVED
    IF (TG_OP = 'INSERT' AND NEW.status = 'APPROVED')
       OR (TG_OP = 'UPDATE' AND NEW.status = 'APPROVED' AND OLD.status != 'APPROVED') THEN

        -- FIX: We only check for FROZEN on manual UPDATEs.
        -- For INSERTs, the BEFORE trigger already guaranteed the account was active
        -- at the exact moment this specific transaction was evaluated in the batch!
        IF TG_OP = 'UPDATE' THEN
            SELECT status INTO v_account_status FROM accounts WHERE account_id = NEW.account_id;
            IF v_account_status = 'FROZEN' THEN
                RAISE EXCEPTION 'Cannot approve transaction. Account is FROZEN.';
            END IF;
        END IF;

        -- Withdraw money
        UPDATE accounts
        SET balance = balance - NEW.amount
        WHERE account_id = NEW.account_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_transactions_as_orchestrator
    AFTER INSERT OR UPDATE ON transactions
    FOR EACH ROW
    EXECUTE FUNCTION fn_trg_transactions_after_save();


-- ============================================================================
-- 3. GENERIC AUDIT LOGGING (AFTER INSERT, UPDATE, DELETE)
-- ============================================================================
-- Function that can be applied to any table, packaging both old and new data into JSONB

CREATE OR REPLACE FUNCTION fn_trg_generic_audit()
RETURNS TRIGGER AS $$
DECLARE
    v_customer_id BIGINT := NULL;
BEGIN
    -- Try to link audit log to a specific customer if possible
    CASE TG_TABLE_NAME
        WHEN 'customers' THEN
            v_customer_id := COALESCE(NEW.customer_id, OLD.customer_id);
        WHEN 'accounts' THEN
            v_customer_id := COALESCE(NEW.customer_id, OLD.customer_id);
        ELSE
            v_customer_id := NULL;
    END CASE;

    INSERT INTO audit_log (customer_id, table_name, operation, old_value, new_value)
    VALUES (
        v_customer_id,
        TG_TABLE_NAME,
        TG_OP,
        CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) ELSE NULL END,
        CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) ELSE NULL END
    );

    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_audit_customers AFTER INSERT OR UPDATE OR DELETE ON customers FOR EACH ROW EXECUTE FUNCTION fn_trg_generic_audit();
CREATE TRIGGER trg_audit_accounts AFTER INSERT OR UPDATE OR DELETE ON accounts FOR EACH ROW EXECUTE FUNCTION fn_trg_generic_audit();


-- ============================================================================
-- 4. CUSTOMER DELETION PROTECTION (BEFORE DELETE)
-- ============================================================================
-- Protection from client deletion if they still have active accounts

CREATE OR REPLACE FUNCTION fn_trg_protect_customer_delete()
RETURNS TRIGGER AS $$
DECLARE
    v_active_accounts_count INT;
BEGIN
    SELECT COUNT(*) INTO v_active_accounts_count
    FROM accounts
    WHERE customer_id = OLD.customer_id AND status = 'ACTIVE';

    IF v_active_accounts_count > 0 THEN
        RAISE EXCEPTION 'Forbidden: Cannot delete customer (ID %) while they have % active bank accounts.',
            OLD.customer_id, v_active_accounts_count;
    END IF;

    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_customers_bd_protection
    BEFORE DELETE ON customers
    FOR EACH ROW
    EXECUTE FUNCTION fn_trg_protect_customer_delete();