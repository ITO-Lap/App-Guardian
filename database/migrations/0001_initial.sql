BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TYPE app_classification AS ENUM ('approved', 'pending_review', 'blocked');
CREATE TYPE update_source_type AS ENUM ('vendor_api', 'vendor_signed_package', 'sparkle', 'microsoft_autoupdate', 'homebrew_cask');
CREATE TYPE update_state AS ENUM ('recommended', 'deferred', 'downloaded', 'validated', 'installing', 'succeeded', 'failed', 'rolled_back', 'cancelled');
CREATE TYPE update_ring AS ENUM ('pilot', 'broad', 'critical_security');
CREATE TYPE audit_action AS ENUM ('scan', 'recommendation', 'approval', 'block', 'source_change', 'download', 'validation', 'install', 'failure', 'rollback', 'deferral', 'admin_change');

CREATE TABLE tenants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  entra_tenant_id text NOT NULL UNIQUE,
  name text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  serial_number text NOT NULL,
  hostname text NOT NULL,
  current_user_name text,
  os_version text,
  agent_version text,
  last_seen_at timestamptz,
  last_scan_at timestamptz,
  scan_state text NOT NULL DEFAULT 'unknown' CHECK (scan_state IN ('unknown','queued','running','succeeded','failed')),
  power_state jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, serial_number)
);

CREATE TABLE applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  bundle_id text NOT NULL,
  display_name text NOT NULL,
  vendor text,
  classification app_classification NOT NULL DEFAULT 'pending_review',
  expected_team_ids text[] NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, bundle_id)
);

CREATE TABLE trusted_update_sources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL UNIQUE REFERENCES applications(id),
  source_type update_source_type NOT NULL,
  source_identifier text NOT NULL,
  source_config jsonb NOT NULL DEFAULT '{}'::jsonb,
  enabled boolean NOT NULL DEFAULT false,
  approved_by text NOT NULL,
  approved_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (source_type <> 'homebrew_cask' OR enabled = true)
);

CREATE TABLE update_policies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL UNIQUE REFERENCES applications(id),
  ring update_ring NOT NULL DEFAULT 'broad',
  silent_install boolean NOT NULL DEFAULT false,
  allow_graceful_quit boolean NOT NULL DEFAULT false,
  minimum_battery_percent smallint NOT NULL DEFAULT 50 CHECK (minimum_battery_percent BETWEEN 0 AND 100),
  minimum_free_bytes bigint NOT NULL DEFAULT 2147483648 CHECK (minimum_free_bytes >= 0),
  maintenance_windows jsonb NOT NULL DEFAULT '[]'::jsonb,
  max_deferrals smallint NOT NULL DEFAULT 3 CHECK (max_deferrals >= 0),
  deadline_at timestamptz,
  retry_limit smallint NOT NULL DEFAULT 3 CHECK (retry_limit BETWEEN 0 AND 10),
  updated_by text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE app_inventory (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_id uuid NOT NULL REFERENCES devices(id),
  application_id uuid NOT NULL REFERENCES applications(id),
  installed_version text NOT NULL,
  bundle_version text,
  install_path text NOT NULL,
  install_source text NOT NULL,
  signing_team_id text,
  last_modified_at timestamptz,
  first_seen_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (device_id, application_id, install_path)
);

CREATE TABLE available_updates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL REFERENCES applications(id),
  version text NOT NULL,
  release_notes_url text,
  artifact_digest_sha256 text,
  artifact_size_bytes bigint CHECK (artifact_size_bytes IS NULL OR artifact_size_bytes >= 0),
  source_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  published_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (application_id, version)
);

CREATE TABLE update_executions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  device_id uuid NOT NULL REFERENCES devices(id),
  application_id uuid NOT NULL REFERENCES applications(id),
  available_update_id uuid NOT NULL REFERENCES available_updates(id),
  state update_state NOT NULL DEFAULT 'recommended',
  requested_by text,
  attempt_count smallint NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  next_attempt_at timestamptz,
  validation_results jsonb NOT NULL DEFAULT '{}'::jsonb,
  failure_code text,
  failure_detail text,
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  actor_id text NOT NULL,
  actor_role text NOT NULL,
  action audit_action NOT NULL,
  subject_type text NOT NULL,
  subject_id text NOT NULL,
  device_id uuid REFERENCES devices(id),
  correlation_id uuid NOT NULL DEFAULT gen_random_uuid(),
  outcome text NOT NULL CHECK (outcome IN ('started','succeeded','failed','denied','skipped')),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX devices_tenant_seen_idx ON devices (tenant_id, last_seen_at DESC);
CREATE INDEX inventory_device_seen_idx ON app_inventory (device_id, last_seen_at DESC);
CREATE INDEX applications_review_idx ON applications (tenant_id, classification, updated_at DESC);
CREATE INDEX executions_device_created_idx ON update_executions (device_id, created_at DESC);
CREATE INDEX executions_retry_idx ON update_executions (state, next_attempt_at) WHERE state = 'failed';
CREATE INDEX audit_tenant_created_idx ON audit_events (tenant_id, created_at DESC);
CREATE INDEX audit_subject_idx ON audit_events (subject_type, subject_id, created_at DESC);

CREATE FUNCTION reject_audit_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'audit_events is append-only';
END;
$$;
CREATE TRIGGER audit_events_immutable
  BEFORE UPDATE OR DELETE ON audit_events
  FOR EACH ROW EXECUTE FUNCTION reject_audit_mutation();

COMMIT;