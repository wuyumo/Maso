CREATE TABLE polar_activation (
  checkout_hash TEXT PRIMARY KEY,
  ticket_hash TEXT UNIQUE,
  customer_id TEXT,
  benefit_id TEXT,
  expires_at INTEGER NOT NULL
);
CREATE INDEX polar_activation_expiry ON polar_activation(expires_at);
