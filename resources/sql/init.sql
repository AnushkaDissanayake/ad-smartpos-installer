-- ==============================================================
--  AD SmartPOS - Database Initialisation Script
--  Managed by: AD SmartPOS installer / setup-database.ps1
--
--  Purpose:
--    Sets up the PostgreSQL database, role, extensions, and
--    schema-level grants required before Spring Boot starts.
--
--    Hibernate (ddl-auto=update) handles all table DDL at
--    application startup — this script only handles the
--    database-level prerequisites.
--
--  Idempotent: safe to run multiple times on the same cluster.
--
--  Placeholders replaced by installer before execution:
--    {{DB_NAME}}    — database name   (e.g. adsmartpos_db)
--    {{DB_USER}}    — application role (e.g. pos_user)
--    {{DB_PASSWORD}} — role password
-- ==============================================================

-- Run as the postgres superuser:
--   psql -U postgres -f init.sql

-- ==============================================================
--  1. Create the application role (if it does not already exist)
-- ==============================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = '{{DB_USER}}'
  ) THEN
    CREATE ROLE "{{DB_USER}}"
      WITH LOGIN
           NOSUPERUSER
           NOCREATEDB
           NOCREATEROLE
           NOINHERIT
           NOREPLICATION
           CONNECTION LIMIT 20
           PASSWORD '{{DB_PASSWORD}}';
    RAISE NOTICE 'Role {{DB_USER}} created.';
  ELSE
    -- Ensure password is up to date (installer may regenerate it)
    ALTER ROLE "{{DB_USER}}" WITH PASSWORD '{{DB_PASSWORD}}';
    RAISE NOTICE 'Role {{DB_USER}} already exists — password updated.';
  END IF;
END;
$$;

-- ==============================================================
--  2. Create the application database (if it does not already exist)
-- ==============================================================
-- NOTE: CREATE DATABASE cannot run inside a transaction block.
--       The installer calls this block separately via psql -c.
--       If you are running the full script manually, the DO block
--       below uses dblink to issue the CREATE DATABASE outside the
--       current transaction.
-- ==============================================================

-- Check and create database using a shell-level \gexec trick.
-- The installer script (setup-database.ps1) calls:
--   psql -U postgres -tc "SELECT 1 FROM pg_database WHERE datname='{{DB_NAME}}'" | grep -q 1 || psql -U postgres -c "CREATE DATABASE ..."
-- The SQL below is kept here for documentation purposes and for
-- direct manual runs where the DBA splits the statements.

-- CREATE DATABASE "{{DB_NAME}}"
--   WITH OWNER      = "{{DB_USER}}"
--        ENCODING   = 'UTF8'
--        LC_COLLATE = 'en_US.UTF-8'
--        LC_CTYPE   = 'en_US.UTF-8'
--        TEMPLATE   = template0
--        CONNECTION LIMIT = -1;

-- ==============================================================
--  3. Connect to the target database for the remaining steps
-- ==============================================================
\connect "{{DB_NAME}}"

-- ==============================================================
--  4. Required PostgreSQL extensions
-- ==============================================================

-- uuid-ossp: provides uuid_generate_v4() used as default PK values
CREATE EXTENSION IF NOT EXISTS "uuid-ossp"
  WITH SCHEMA public;
COMMENT ON EXTENSION "uuid-ossp" IS
  'UUID generation functions (uuid_generate_v4 used as default PK)';

-- pgcrypto: provides gen_random_bytes(), crypt(), encode() for
--           server-side hashing and token generation
CREATE EXTENSION IF NOT EXISTS "pgcrypto"
  WITH SCHEMA public;
COMMENT ON EXTENSION "pgcrypto" IS
  'Cryptographic functions for server-side hashing and random tokens';

-- pg_trgm (optional): trigram indexes for fast ILIKE / full-text
-- searches on product names, customer names, etc.
CREATE EXTENSION IF NOT EXISTS "pg_trgm"
  WITH SCHEMA public;
COMMENT ON EXTENSION "pg_trgm" IS
  'Trigram indexes for fast similarity / ILIKE searches';

-- ==============================================================
--  5. Schema-level grants
-- ==============================================================

-- Allow pos_user to use the public schema
GRANT USAGE  ON SCHEMA public TO "{{DB_USER}}";

-- Grant on all existing tables (Hibernate may create some before
-- this script runs on a re-initialisation)
GRANT SELECT, INSERT, UPDATE, DELETE
  ON ALL TABLES    IN SCHEMA public TO "{{DB_USER}}";

GRANT USAGE, SELECT
  ON ALL SEQUENCES IN SCHEMA public TO "{{DB_USER}}";

GRANT EXECUTE
  ON ALL FUNCTIONS IN SCHEMA public TO "{{DB_USER}}";

-- ==============================================================
--  6. Default privileges (applies to objects created in future
--     by the postgres superuser on behalf of the application)
-- ==============================================================
ALTER DEFAULT PRIVILEGES
  IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES    TO "{{DB_USER}}";

ALTER DEFAULT PRIVILEGES
  IN SCHEMA public
  GRANT USAGE, SELECT                  ON SEQUENCES TO "{{DB_USER}}";

ALTER DEFAULT PRIVILEGES
  IN SCHEMA public
  GRANT EXECUTE                        ON FUNCTIONS TO "{{DB_USER}}";

-- ==============================================================
--  7. Ownership transfer (so pos_user can ALTER its own tables)
--     Uncomment if Hibernate needs CREATE INDEX etc. on its tables.
-- ==============================================================
-- REASSIGN OWNED BY postgres TO "{{DB_USER}}";

-- ==============================================================
--  8. Verification query (printed to psql output)
-- ==============================================================
DO $$
DECLARE
  ext_count   INTEGER;
  role_exists BOOLEAN;
BEGIN
  SELECT COUNT(*) INTO ext_count
    FROM pg_extension
   WHERE extname IN ('uuid-ossp', 'pgcrypto', 'pg_trgm');

  SELECT EXISTS (
    SELECT 1 FROM pg_roles WHERE rolname = '{{DB_USER}}'
  ) INTO role_exists;

  RAISE NOTICE '--------------------------------------------';
  RAISE NOTICE 'AD SmartPOS DB Init Summary';
  RAISE NOTICE '  Database : {{DB_NAME}}';
  RAISE NOTICE '  Role     : {{DB_USER}} (exists: %)', role_exists;
  RAISE NOTICE '  Extensions installed: %/3', ext_count;
  RAISE NOTICE '--------------------------------------------';
  RAISE NOTICE 'Hibernate will create tables on first start.';
END;
$$;
