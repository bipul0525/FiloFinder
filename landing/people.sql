-- One row per day, country, version and macOS; the numbers are sums, never single people.
-- first: opened it for the first time ever. week, month: for the first time that week or month,
-- so their sums over a week or a month are that week's or month's people.
CREATE TABLE IF NOT EXISTS days (
  day TEXT NOT NULL, country TEXT NOT NULL, version TEXT NOT NULL, macos TEXT NOT NULL,
  people INTEGER NOT NULL, first INTEGER NOT NULL, week INTEGER NOT NULL, month INTEGER NOT NULL,
  PRIMARY KEY (day, country, version, macos)
) WITHOUT ROWID;
