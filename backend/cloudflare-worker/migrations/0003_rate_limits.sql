-- Per-source request throttling for the public (client-token) endpoints.
-- The client token ships inside the app binary and is therefore public; without
-- a counter, anyone who extracts it can drive the paid AI proxy without limit.
CREATE TABLE IF NOT EXISTS rate_limits (
  key TEXT NOT NULL,
  bucket INTEGER NOT NULL,
  count INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (key, bucket)
);

CREATE INDEX IF NOT EXISTS rate_limits_bucket_idx ON rate_limits (bucket);
