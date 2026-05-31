
ALTER TABLE transactions
ADD CONSTRAINT chk_transactions_risk_score
CHECK (risk_score >= 0 AND risk_score <= 100);

ALTER TABLE fraud_alerts
ADD CONSTRAINT chk_alerts_risk_score
CHECK (risk_score >= 0 AND risk_score <= 100);

-- client cannot have two active accounts at one time with similar in currency!
CREATE UNIQUE INDEX uq_active_account_currency
ON accounts (customer_id, currency)
WHERE status = 'ACTIVE';

-- when transaction is suspicious (FLAGGED), its risk_score cannot be 0
ALTER TABLE transactions
ADD CONSTRAINT chk_flagged_transaction_risk
CHECK (
    status != 'FLAGGED' OR risk_score > 0
);