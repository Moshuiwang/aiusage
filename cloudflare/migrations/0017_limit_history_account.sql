-- Existing history has no reliable per-observation account evidence; leave it NULL.
ALTER TABLE limit_window_history ADD COLUMN account_fingerprint TEXT;
ALTER TABLE limit_window_history ADD COLUMN plan TEXT;
